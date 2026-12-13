#pragma once

#include <filesystem>
#include <iomanip>
#include <stdexcept>
#include <utility>
#include <string>

#include <minimal_uuid4/minimal_uuid4.h>
#include <nlohmann/json.hpp>

#include "util/misc.h"

namespace uma::chara_detail::provenance {

using Digest = std::string (*)(const std::string &);
using Json = nlohmann::ordered_json;
using Path = std::filesystem::path;

// The card list describes the representative output order. It is not an ONNX input.
// Keep only the generation metadata once the session has consumed the buffer.
struct Generation {
    Path root;
    Digest digest = nullptr;
    Json fields;

    template<class Loader>
    static auto load(Generation &destination, const Path &root, const Path &modules, const Path &model,
                     Digest hash, Loader loader) {
        auto bytes = io_util::read(model);
        const auto cards = io_util::read(modules / "character_card_info.json");
        const auto order = Json::parse(cards);
        const auto version = Json::parse(io_util::read(modules / "version_info.json"));
        if (!order.is_array() || order.empty() || !version.at("recognizer_version").is_string()
            || !version.at("region").is_string()) {
            throw std::runtime_error("Incomplete recognition snapshot");
        }
        Generation next{root, hash, {{"schema_version", 1},
                                     {"generation", minimal_uuid4::Generator().uuid4().str()},
                                     {"region", version.at("region")},
                                     {"recognizer_version", version.at("recognizer_version")},
                                     {"character_onnx_sha256", hash(bytes)},
                                     {"ordered_mapping_sha256", hash(cards)}}};
        auto session = loader(bytes);
        destination = std::move(next);
        return session;
    }

    // One creator per ID. Even a torn first attempt reserves the directory.
    void publish(const Path &capture, const std::string &record, const std::string &prediction,
                 const std::string &factor_hash) const {
        if (!digest || factor_hash.empty() || digest(io_util::read(capture / "factor.png")) != factor_hash
            || io_util::read(capture / "record.json") != record
            || io_util::read(capture / "prediction.json") != prediction) {
            throw std::runtime_error("Capture changed");
        }
        const auto dir = root / capture.filename();
        std::filesystem::create_directories(root);
        if (!std::filesystem::create_directory(dir)) {
            throw std::runtime_error("Reserved capture");
        }
        auto receipt = fields;
        receipt["record_id"] = capture.filename().string();
        receipt["record_sha256"] = digest(record);
        receipt["prediction_sha256"] = digest(prediction);
        receipt["factor_png_sha256"] = factor_hash;
        io_util::replace(dir / "recognition-provenance.json", receipt.dump());
    }
};

// Mark before any update writes, even if regeneration will produce identical bytes.
inline void invalidate(const Path &root, const Path &capture) {
    if (!root.empty() && std::filesystem::exists(root / capture.filename())) {
        std::filesystem::create_directory(root / capture.filename() / "regenerated");
    }
}

}  // namespace uma::chara_detail::provenance
