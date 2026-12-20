# Parakeet Unified (English)

> Measured on an Apple M5 with macOS 27.0.1 in October 2026, over the full
> FLEURS test sets. Use these numbers as a guide: results on your Mac and with
> your own recordings can differ.

NVIDIA's Parakeet Unified 0.6B, English only. One of the fastest models measured, and on LibriSpeech the most accurate English model that uses under 1 GB of memory. On FLEURS English `ggml.cohere-transcribe-2.0-nano@q8_0`, at 0.73 GB, is 0.25 points better.

## Measurements

Full FLEURS English (`en_us`), 2026-10-21 to 2026-10-23, speech 0.2 (FluidAudio 0.17.7, transcribe.cpp 0.4.1). Word error rate (WER) in percent, lower is better; speed in multiples of real time.

| row | en | speed | memory |
| --- | --- | --- | --- |
| `fluid.parakeet-unified@int8` | 4.90 | 163x | 0.70 GB |
| `ggml.parakeet-unified-en-0.6b@q8_0` | 4.92 | 104x | 0.94 GB |
| `fluid.parakeet-unified@fp16` | 4.90 | 166x | 1.29 GB |

The two Core ML precisions give the same accuracy and speed; fp16 only uses 583 MB more memory. The ggml build matches that accuracy at about two thirds of the speed, the same result as Parakeet v3.

## When to choose it

English where speed matters. For the best English accuracy, `ggml.cohere-transcribe-2.0@q8_0` is 1.25 points better on FLEURS English and 0.16 to 0.43 points better on LibriSpeech, at about a quarter of the speed and 3.7 times the memory (Cohere measured 2026-12-13; this row re-run on FluidAudio 0.18.8 and macOS 27.3 on 2026-12-20: 4.91 on FLEURS, 1.83 and 3.38 on LibriSpeech, 159-216x). The nano build, `ggml.cohere-transcribe-2.0-nano@q8_0`, uses about the same memory as `@int8`; it is 0.25 points better on FLEURS and 0.13 to 0.36 points worse on LibriSpeech, at about two thirds of the speed.

FluidAudio 0.18.8 made both Core ML builds 6 to 9 percent faster on files, by computing part of each decoding step once instead of at every step. Accuracy moved by at most 0.02 points. Streaming speed is unchanged.

## Limits

- **English only**, and it takes no language setting.
- **Custom vocabulary works on the Core ML builds only**, through the small helper model `fluid.parakeet-ctc-110m`.
