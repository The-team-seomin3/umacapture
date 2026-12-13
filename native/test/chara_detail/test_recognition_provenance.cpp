#include <doctest/doctest.h>

#include "chara_detail/recognition_provenance.h"

namespace {

using namespace uma::chara_detail::provenance;
namespace io = uma::io_util;

// A transparent digest and loader make the exact input buffers observable without ONNX.
std::string tagged(const std::string &bytes) {
    return "input-" + bytes;
}

struct Fixture {
    Path root = std::filesystem::temp_directory_path() / minimal_uuid4::Generator().uuid4().str();
    Path model = root / "character.onnx";
    Path cards = root / "character_card_info.json";
    Path storage = root / "kr_recognition";

    Fixture() {
        std::filesystem::create_directory(root);
        io::write(model, "initial");
        io::write(cards, "[1,2]");
        io::write(root / "version_info.json", R"({"region":"JPN","recognizer_version":"same"})");
    }

    ~Fixture() {
        std::error_code ignored;
        std::filesystem::remove_all(root, ignored);
    }

    Path capture(const std::string &id) const {
        const auto dir = root / id;
        std::filesystem::create_directory(dir);
        io::write(dir / "record.json", id);
        io::write(dir / "prediction.json", "prediction");
        io::write(dir / "factor.png", "pixels");
        return dir;
    }
};

TEST_CASE_FIXTURE(Fixture, "Representative receipt follows a loaded buffer across replacement and restart") {
    Generation live;
    const auto loaded = Generation::load(live, storage, root, model, tagged, [&](const auto &buffer) {
        io::write(model, "replacement");
        io::write(cards, "[2,1]");
        return buffer;
    });
    CHECK(loaded == "initial");
    for (const std::string id : {"one", "two"}) {
        live.publish(capture(id), id, "prediction", "input-pixels");
        const auto saved = Json::parse(io::read(storage / id / "recognition-provenance.json"));
        CHECK(saved.at("generation") == live.fields.at("generation"));
        CHECK(saved.at("record_id") == id);
        CHECK(saved.at("character_onnx_sha256") == tagged(loaded));
        CHECK(saved.at("ordered_mapping_sha256") == tagged("[1,2]"));
    }
    Generation restart;
    auto loader = [](const auto &bytes) { return bytes; };
    CHECK(Generation::load(restart, storage, root, model, tagged, loader) == "replacement");
    CHECK(restart.fields.at("ordered_mapping_sha256") == tagged("[2,1]"));
    CHECK(restart.fields.at("generation") != live.fields.at("generation"));
    const auto before = restart.fields;
    CHECK_THROWS(Generation::load(restart, storage, root, model, tagged, [](const auto &) -> int {
        throw std::runtime_error("rejected model");
    }));
    CHECK(restart.fields == before);
    Generation::load(restart, storage, root, model, tagged, loader);
    CHECK(restart.fields.at("generation") != before.at("generation"));
}

TEST_CASE_FIXTURE(Fixture, "No reconstruction of legacy, interrupted, edited or regenerated originals") {
    Generation live;
    Generation::load(live, storage, root, model, tagged, [](const auto &) { return true; });
    invalidate(storage, capture("legacy"));
    CHECK_FALSE(std::filesystem::exists(storage));
    const auto dir = capture("one");
    CHECK_THROWS(live.publish(dir, "one", "prediction", "changed"));
    std::filesystem::create_directories(storage / "one");
    io::write(storage / "one" / "recognition-provenance.json.part", "torn");
    CHECK_THROWS(live.publish(dir, "one", "prediction", "input-pixels"));
    const auto second = capture("two");
    live.publish(second, "two", "prediction", "input-pixels");
    const auto receipt = storage / "two" / "recognition-provenance.json";
    const auto bytes = io::read(receipt);
    CHECK_THROWS(live.publish(second, "two", "prediction", "input-pixels"));
    io::write(second / "record.json", "inheritance edit");
    CHECK_THROWS(live.publish(second, "two", "prediction", "input-pixels"));
    invalidate(storage, second);
    CHECK(std::filesystem::exists(storage / "two" / "regenerated"));
    CHECK(io::read(receipt) == bytes);
}

}  // namespace
