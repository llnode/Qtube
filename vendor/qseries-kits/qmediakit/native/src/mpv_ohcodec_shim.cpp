// Shared compatibility symbol required by HarmonyOS OHCodec libmpv builds
// (deduplicated across Qwitter, Tiktoq, Qgram, and future libmpv-based Q-series apps).
extern "C" void ff_ohcodec_discard_buffer(void*) {}
