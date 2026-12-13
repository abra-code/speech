# GigaAM Multilingual v2

> Measured on an Apple M5 with macOS 27.2.1 in December 2026, over the full
> FLEURS test sets. Use these numbers as a guide: results on your Mac and with
> your own recordings can differ.

GigaAM Multilingual v2 (ai-sage/GigaAM-Multilingual-v2, MIT), a 0.78B encoder with an RNN-T (recurrent neural network transducer) head, covering 21 languages. In the four European languages tested it beats every row measured before it in Polish, German and Spanish, at about 97 times real time.

## Measurements

Full FLEURS test sets, 2026-12-12, speech 0.2.1 (transcribe.cpp 0.6.0). Word error rate (WER) in percent, lower is better; speed in multiples of real time.

| row | pl | de | es | fr | speed | memory |
| --- | --- | --- | --- | --- | --- | --- |
| `ggml.gigaam-multilingual-v2-e2e-rnnt@q8_0` | 4.58 | 3.85 | 2.92 | 4.57 | 95-99x | 1.05-1.09 GB |
| `ggml.cohere-transcribe-2.0@q8_0` | 2.80 | 2.67 | 2.25 | 3.31 | 40-49x | 2.57-2.60 GB |
| best earlier row | 5.81 | 4.05 | 2.99 | 4.52 | 10-15x | |
| Apple | 13.16 | 6.51 | 4.55 | 7.48 | | |

The best earlier rows are `ggml.whisper-large-v3-turbo@q8_0` in Polish, `ggml.qwen3-asr-1.7b@q8_0` in German and `mlx.qwen3-asr-1.7b@8bit` in Spanish and French. In French GigaAM is level with the best earlier row, at about nine times its speed. Against Apple it makes 36 to 65 percent fewer errors.

Cohere Transcribe 2.0 is more accurate in all four languages, by 0.7 to 1.8 points, at half the speed and two and a half times the memory.

Not measured yet: the `@q4_k_m` build (on a 20-row Polish check, too small to rank, it went from 6.82 to 7.07), and English, Russian and the other languages on the list.

## Limits

- **No language identification.** The model needs a language, and `speech` refuses to run it without `--language` rather than guess.
- **Word timings are rebuilt from its tokens.** transcribe.cpp returns GigaAM's timed tokens but no words and no segments, so `speech` groups the tokens into words by the library's own SentencePiece rules; that is what gives it word timestamps and subtitle cues of normal length (docs/engines.md).
- **Long recordings are transcribed in 30-second pieces**, cut at pauses, the default for an encoder family; it was measured for Parakeet, not swept for this family (docs/engines.md). Audio up to 50 seconds is given whole.
- **No live mode**: the row transcribes files only.
