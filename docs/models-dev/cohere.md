# Cohere Transcribe 2.0

> Measured on an Apple M5 with macOS 27.2.1 in December 2026, over the full
> FLEURS test sets. Use these numbers as a guide: results on your Mac and with
> your own recordings can differ.

Cohere Transcribe 2.0 (2.1B parameters, Apache 2.0) and its nano version (0.46B), covering 14 languages with language identification and word timestamps. The 2.0 model is the most accurate row measured in all four European languages tested, 0.7 to 3 points ahead of the best earlier row and three to four times faster than it.

## Measurements

Full FLEURS test sets, 2026-12-12, speech 0.2.1 (transcribe.cpp 0.6.0). Word error rate (WER) in percent, lower is better; speed in multiples of real time.

| row | pl | de | es | fr | speed | memory |
| --- | --- | --- | --- | --- | --- | --- |
| `ggml.cohere-transcribe-2.0@q8_0` | 2.80 | 2.67 | 2.25 | 3.31 | 40-49x | 2.57-2.60 GB |
| `ggml.cohere-transcribe-2.0-nano@q8_0` | 5.76 | 3.99 | 2.91 | 5.01 | 103-120x | 0.71-0.75 GB |
| best earlier row | 5.81 | 4.05 | 2.99 | 4.52 | 10-15x | |
| Apple | 13.16 | 6.51 | 4.55 | 7.48 | | |

The best earlier rows are `ggml.whisper-large-v3-turbo@q8_0` in Polish, `ggml.qwen3-asr-1.7b@q8_0` in German and `mlx.qwen3-asr-1.7b@8bit` in Spanish and French. Apple's Polish is dictation, which is all macOS has for Polish.

The 2.0 model makes 51 to 79 percent fewer errors than Apple. The nano version makes 33 to 56 percent fewer, in under a third of the memory and at more than twice the speed. In German and Spanish nano matches or beats every row measured before these.

Not measured yet: the two `@q4_k_m` builds (on a 20-row Polish check, too small to rank, 2.0 went from 4.04 to 4.55 and nano stayed at 9.34), and English, Chinese and the other languages on the list.

## Limits

- **Numbers come out as digits** ("$250,000"). The scorer does not normalize numbers, so against FLEURS references that spell them out each one counts as errors, as it does for Whisper and Qwen3-ASR. The scores above are a little worse than what a reader would count.
- **Long recordings are transcribed in 15-second pieces**, cut at pauses, the default for a family whose decoder writes text token by token. That length was measured for Qwen3-ASR and Canary, not swept for this family (docs/engines.md). Audio up to 50 seconds is given whole.
- **No live mode**: the rows transcribe files only.
- **Language identification works**: on a Polish passage with no `--language`, the 2.0 model identified Polish.
