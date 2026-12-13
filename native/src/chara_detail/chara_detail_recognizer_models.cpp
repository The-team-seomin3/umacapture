// Desktop definition of recognizer_impl::makePredictor (declared in chara_detail/recognizer_prediction.h).
//
// Why this is per platform: on desktop a model runs in process through onnxruntime (recognizer::Model, which
// includes cv/model.h), and it is found as a file under the installed module directory. The Wasm build links no
// onnxruntime and defines the same function in native/wasm/wasm_recognizer_models.cpp; the onnxruntime-less
// umacapture_tests target links a fake. So this is the only translation unit that names recognizer::Model, and
// it also binds the KR representative session to its load buffer. The constructors that call makePredictor and the decoders live, once for every
// platform, in chara_detail_recognizer.cpp.

#include <memory>

#include "chara_detail/recognizer_prediction.h"
#include "cv/model.h"

#ifdef UMACAPTURE_KR_VARIANT
#include <windows.h>
#include <bcrypt.h>
#pragma comment(lib, "bcrypt.lib")
#endif

namespace uma::chara_detail::recognizer_impl {

template<typename Decoder>
PredictorFor<Decoder> makePredictor(
    const std::filesystem::path &module_root_dir, const std::string &module_path, const std::string &name) {
    return std::make_unique<recognizer::Model<Decoder>>(module_root_dir / module_path, name);
}

#ifdef UMACAPTURE_KR_VARIANT
static std::string sha256(const std::string &bytes) {
    unsigned char result[32];
    if (bytes.size() > ULONG_MAX ||
        BCryptHash(BCRYPT_SHA256_ALG_HANDLE, nullptr, 0,
                   reinterpret_cast<PUCHAR>(const_cast<char *>(bytes.data())), static_cast<ULONG>(bytes.size()),
                   result, sizeof(result)) < 0) {
        throw std::runtime_error("Cannot hash recognition input");
    }
    std::ostringstream out;
    for (const auto byte : result) {
        out << std::hex << std::setfill('0') << std::setw(2) << static_cast<unsigned>(byte);
    }
    return out.str();
}

PredictorFor<CharaDecoder> loadRepresentative(
    const std::filesystem::path &modules, const std::string &path, provenance::Generation &generation) {
    try {
        return provenance::Generation::load(
            generation, generation.root, modules, modules / path, sha256, [&](std::string &bytes) {
                return std::make_unique<recognizer::Model<CharaDecoder>>(modules / path, "character", &bytes);
            });
    } catch (...) {
        // A missing mapping snapshot must not disable ordinary capture. No evidence on the fallback path.
        log_warning("Representative load evidence unavailable");
        return makePredictor<CharaDecoder>(modules, path, "character");
    }
}
#endif

template PredictorFor<IndexDecoder> makePredictor<IndexDecoder>(
    const std::filesystem::path &, const std::string &, const std::string &);
template PredictorFor<CharaDecoder> makePredictor<CharaDecoder>(
    const std::filesystem::path &, const std::string &, const std::string &);
template PredictorFor<RacePlaceDecoder> makePredictor<RacePlaceDecoder>(
    const std::filesystem::path &, const std::string &, const std::string &);
template PredictorFor<DateTimeDecoder> makePredictor<DateTimeDecoder>(
    const std::filesystem::path &, const std::string &, const std::string &);

}  // namespace uma::chara_detail::recognizer_impl
