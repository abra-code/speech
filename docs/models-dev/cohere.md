# Cohere Transcribe 2.0

> Measured on an Apple M5 with macOS 27.2.1 in December 2026, over the full
> FLEURS and LibriSpeech test sets. Use these numbers as a guide: results on
> your Mac and with your own recordings can differ.

Cohere Transcribe 2.0 (2.1B parameters, Apache 2.0) and its nano version (0.46B), covering 14 languages with language identification and word timestamps. The 2.0 model is the most accurate row measured in all four European languages tested, 0.7 to 3 points ahead of the best earlier row and three to four times faster than it. In Chinese it is also the most accurate row, but only 0.2 points ahead. In FLEURS English it is level with the best earlier row at 3.5 times its speed, and on LibriSpeech only the Granite rows beat it.

## Measurements

Full FLEURS test sets, 2026-12-12 and 13, speech 0.2.1 (transcribe.cpp 0.6.0). Word error rate (WER) in percent, lower is better; speed in multiples of real time.

| row | en | pl | de | es | fr | speed | memory |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `ggml.cohere-transcribe-2.0@q8_0` | 3.66 | 2.80 | 2.67 | 2.25 | 3.31 | 40-56x | 2.57-2.60 GB |
| `ggml.cohere-transcribe-2.0-nano@q8_0` | 4.66 | 5.76 | 3.99 | 2.91 | 5.01 | 103-134x | 0.71-0.75 GB |
| `ggml.cohere-transcribe-2.0@q4_k_m` | 3.70 | 2.84 | 2.65 | 2.23 | 3.28 | 44-58x | 1.62-1.64 GB |
| `ggml.cohere-transcribe-2.0-nano@q4_k_m` | 4.70 | 5.92 | 4.05 | 2.88 | 5.03 | 96-146x | 0.52-0.56 GB |
| best earlier row | 3.74 | 5.81 | 4.05 | 2.99 | 4.52 | 10-16x | |
| Apple | 8.00 | 13.16 | 6.51 | 4.55 | 7.48 | | |

The best earlier rows are `ggml.qwen3-asr-1.7b@q8_0` in English and German, `ggml.whisper-large-v3-turbo@q8_0` in Polish and `mlx.qwen3-asr-1.7b@8bit` in Spanish and French. Apple's Polish is dictation, which is all macOS has for Polish.

The 2.0 model makes 51 to 79 percent fewer errors than Apple. The nano version makes 33 to 56 percent fewer, in under a third of the memory and at more than twice the speed. In German and Spanish nano matches or beats every row measured before these. In English it is sixth of 43 rows.

FLEURS cmn_hans_cn, 2026-12-13, same build. Character error rate (CER) in percent, since Chinese is written without spaces and the WER is close to 100 for every row:

| row | CER | speed | memory |
| --- | --- | --- | --- |
| `ggml.cohere-transcribe-2.0@q8_0` | 6.83 | 53x | 2.59 GB |
| `ggml.cohere-transcribe-2.0-nano@q8_0` | 8.84 | 123x | 0.75 GB |
| `ggml.cohere-transcribe-2.0@q4_k_m` | 6.88 | 46x | 1.64 GB |
| `ggml.cohere-transcribe-2.0-nano@q4_k_m` | 8.88 | 117x | 0.56 GB |
| `mlx.qwen3-asr-1.7b@8bit` (best earlier row) | 7.04 | 17x | 3.98 GB |
| `ggml.qwen3-asr-1.7b@q8_0` | 7.19 | 20x | 2.59 GB |
| `ggml.qwen3-asr-0.6b@q4_k_m` | 7.49 | 50x | 0.99 GB |
| `apple.transcriber` | 8.99 | | |

The Qwen3-ASR rows were measured on macOS 27.0.1 in October 2026. The 2.0 model's lead is much smaller here than in the European languages: 3 percent fewer errors than the best Qwen3-ASR row, at three times its speed, and 24 percent fewer than Apple. Nano is level with Apple, and behind every Qwen3-ASR row as well as `ggml.whisper-large-v3-turbo@q8_0` (8.53) and `mlx.whisper-large-v3-turbo` (8.49).

LibriSpeech, 2026-12-13, same build:

| row | test-clean | test-other | speed |
| --- | --- | --- | --- |
| `ggml.cohere-transcribe-2.0@q8_0` | 1.67 | 2.95 | 40-42x |
| `ggml.cohere-transcribe-2.0-nano@q8_0` | 1.96 | 3.74 | 103-107x |
| `ggml.cohere-transcribe-2.0@q4_k_m` | 1.68 | 2.98 | 39-43x |
| `ggml.cohere-transcribe-2.0-nano@q4_k_m` | 1.96 | 3.76 | 109-112x |
| best row | 1.42 | 2.84 | 12-33x |
| `fluid.parakeet-unified@int8` | 1.83 | 3.38 | 159-170x |
| Apple | 2.33 | 4.91 | |

The best rows are `ggml.granite-speech-4.1-2b-nar@q8_0` on test-clean and `ggml.granite-speech-4.1-2b@q8_0` on test-other. Against Apple the gap is smaller on these audiobooks than on FLEURS: 28 to 40 percent fewer errors for the 2.0 model, 16 to 24 percent for nano. Nano is ahead of the English-only Parakeet Unified on FLEURS (4.66 against 4.91) and behind it on both LibriSpeech splits.

The `@q4_k_m` builds (measured 2026-12-13, same build) are level with `@q8_0` on accuracy: the 2.0 model within 0.05 points on every set, nano within 0.06 except Polish (5.92 against 5.76). They take 0.95 GB (2.0) and 0.2 GB (nano) less memory, at about the same speed (the 2.0 model is 13 percent slower in Chinese). For the 2.0 model that makes `@q4_k_m` the better download where memory is short.

Not measured yet: the other eight languages on the list (it, pt, el, nl, ja, ko, vi, ar).

## Limits

- **Numbers come out as digits** ("$250,000"). The scorer does not normalize numbers, so against FLEURS references that spell them out each one counts as errors, as it does for Whisper and Qwen3-ASR. The scores above are a little worse than what a reader would count.
- **Long recordings are transcribed in 15-second pieces**, cut at pauses, the default for a family whose decoder writes text token by token. That length was measured for Qwen3-ASR and Canary, not swept for this family (docs/engines.md). Audio up to 50 seconds is given whole.
- **No live mode**: the rows transcribe files only.
- **Language identification works**: on a Polish passage with no `--language`, the 2.0 model identified Polish.
