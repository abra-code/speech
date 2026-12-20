# GigaAM Multilingual v2

> Measured on an Apple M5 with macOS 27.2.1 in December 2026, over the full
> FLEURS and LibriSpeech test sets. Use these numbers as a guide: results on
> your Mac and with your own recordings can differ.

GigaAM Multilingual v2 (ai-sage/GigaAM-Multilingual-v2, MIT), a 0.78B encoder with an RNN-T (recurrent neural network transducer) head, covering 21 languages. In the four European languages tested it beats every row measured before it in Polish, German and Spanish, at about 97 times real time. English is its weakest measured language.

## Measurements

Full FLEURS test sets, 2026-12-12 and 13, speech 0.2.1 (transcribe.cpp 0.6.0). Word error rate (WER) in percent, lower is better; speed in multiples of real time.

| row | en | pl | de | es | fr | speed | memory |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `ggml.gigaam-multilingual-v2-e2e-rnnt@q8_0` | 5.18 | 4.58 | 3.85 | 2.92 | 4.57 | 95-100x | 1.05-1.09 GB |
| `ggml.gigaam-multilingual-v2-e2e-rnnt@q4_k_m` | 5.26 | 5.06 | 3.87 | 2.93 | 4.66 | 92-96x | 0.68-0.70 GB |
| `ggml.cohere-transcribe-2.0@q8_0` | 3.66 | 2.80 | 2.67 | 2.25 | 3.31 | 40-56x | 2.57-2.60 GB |
| best earlier row | 3.74 | 5.81 | 4.05 | 2.99 | 4.52 | 10-16x | |
| Apple | 8.00 | 13.16 | 6.51 | 4.55 | 7.48 | | |

The best earlier rows are `ggml.qwen3-asr-1.7b@q8_0` in English and German, `ggml.whisper-large-v3-turbo@q8_0` in Polish and `mlx.qwen3-asr-1.7b@8bit` in Spanish and French. In French GigaAM is level with the best earlier row, at about nine times its speed. Against Apple it makes 35 to 65 percent fewer errors on FLEURS.

Cohere Transcribe 2.0 is more accurate in all five languages, by 0.7 to 1.8 points, at half the speed and two and a half times the memory.

In English GigaAM is 16th of 43 rows on FLEURS. On LibriSpeech (2026-12-13) it scored 2.63 on test-clean and 4.63 on test-other at 84-85x, where Apple's transcriber scored 2.33 and 4.91: behind Apple on the clean audiobooks, slightly ahead on the harder ones. `fluid.parakeet-unified@int8`, English only, is ahead of it on all three English sets (4.91, 1.83, 3.38) at about twice its speed.

The `@q4_k_m` build (2026-12-13, same build) takes 0.37 GB less memory and is within 0.1 points of `@q8_0` in English, German, Spanish and French, but 0.5 points worse in Polish (5.06 against 4.58), still ahead of every row measured before GigaAM. On LibriSpeech it scored 2.64 and 4.76 at 82-84x.

Not measured yet: Russian and the other languages on the list.

## Limits

- **No language identification.** The model needs a language, and `speech` refuses to run it without `--language` rather than guess.
- **Word timings are rebuilt from its tokens.** transcribe.cpp returns GigaAM's timed tokens but no words and no segments, so `speech` groups the tokens into words by the library's own SentencePiece rules; that is what gives it word timestamps and subtitle cues of normal length (docs/engines.md).
- **Long recordings are transcribed in 30-second pieces**, cut at pauses, the default for an encoder family; it was measured for Parakeet, not swept for this family (docs/engines.md). Audio up to 50 seconds is given whole.
- **No live mode**: the row transcribes files only.
