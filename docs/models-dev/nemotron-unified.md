# Nemotron Unified

> Measured on an Apple M5 with macOS 27.2.1 and 27.3 in December 2026, over the
> full FLEURS and LibriSpeech test sets and the continuous FLEURS and LibriSpeech
> passages. Use these numbers as a guide: results on your Mac and with your own
> recordings can differ.

NVIDIA's `nemotron-labs-unified-asr-0.6b`: the Parakeet Unified architecture trained on 25 European languages, one set of weights for files and for live use. Live use is the reason to choose it: on continuous European speech it shows text in 2 to 4 seconds, 8 to 9 seconds sooner than the live rows that beat it on accuracy. It is the most accurate live row measured in Polish, and in English its quickest tier is level with the best English-only live row. On files it is mid-table: more accurate than Parakeet v3's Core ML build in four of five languages, and behind Cohere Transcribe 2.0, its nano version and GigaAM in all five.

## Measurements

Full FLEURS test sets and LibriSpeech, 2026-12-12 and 13, speech 0.2.1 (FluidAudio 0.18.6, transcribe.cpp 0.6.0); the two `fluid.nemotron-unified` rows measured again on 2026-12-20 with FluidAudio 0.18.8 on macOS 27.3. Word error rate (WER) in percent, lower is better; speed in multiples of real time.

| row | en | pl | de | es | fr | test-clean | test-other | speed | memory |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `fluid.nemotron-unified@int8` | 5.37 | 7.42 | 5.49 | 3.51 | 6.47 | 2.02 | 3.56 | 126-178x | 0.71 GB |
| `fluid.nemotron-unified@fp16` | 5.41 | 7.27 | 5.46 | 3.50 | 6.48 | 2.01 | 3.54 | 123-175x | 1.29-1.30 GB |
| `ggml.nemotron-labs-unified-asr-0.6b@q8_0` | 5.36 | 7.20 | 5.28 | 3.38 | 6.24 | 1.95 | 3.46 | 79-101x | 0.96-1.00 GB |
| `ggml.nemotron-labs-unified-asr-0.6b@q4_k_m` | 5.36 | 7.55 | 5.48 | 3.39 | 6.75 | 1.96 | 3.56 | 82-96x | 0.71-0.74 GB |
| `fluid.parakeet-v3@int8` | 5.94 | 7.75 | 5.56 | 4.68 | 6.44 | 2.24 | 4.07 | | 0.57 GB |
| `ggml.cohere-transcribe-2.0-nano@q8_0` | 4.66 | 5.76 | 3.99 | 2.91 | 5.01 | 1.96 | 3.74 | 103-134x | 0.71-0.75 GB |
| Apple | 8.00 | 13.16 | 6.51 | 4.55 | 7.48 | 2.33 | 4.91 | | |

The two Core ML precisions are within 0.05 points of each other except in Polish, where fp16 is 0.15 points better; fp16 uses 0.59 GB more memory. The ggml `@q8_0` build is up to a quarter point more accurate than fp16 at about half the speed. The ggml `@q4_k_m` build saves 0.25 GB against `@q8_0` but loses 0.2 to 0.5 points in Polish, German and French; against `@int8`, in the same memory and at about half the speed, it is ahead in Spanish and behind in Polish and French. Against Parakeet v3's Core ML build, `@int8` is 0.1 to 1.2 points more accurate in English, Polish, German and Spanish and level in French. The nano build of Cohere Transcribe 2.0, in about the same memory, is 0.6 to 1.7 points more accurate in all five languages at two thirds of the speed, but it covers 14 languages, not 25. Apple's Polish is dictation, which is all macOS has for Polish.

The `@stream-*` rows were measured live only.

## Live

Continuous FLEURS passages (20 passages of about a minute per language), 2026-12-13 and 14, against the other live rows on the same audio. First text is the median wait for the first words; finals behind is the median distance between the speaker and the committed text. The ggml column is `ggml.nemotron-labs-unified-asr-0.6b@q8_0`; the three `@stream-*` columns are the Core ML tiers.

| | ggml `@q8_0` | `@stream-2080` | `@stream-1120` | `@stream-560` | `fluid.parakeet-v3@int8` | Apple's best live row |
| --- | --- | --- | --- | --- | --- | --- |
| Polish WER | 9.67 | 9.83 | 9.92 | 10.84 | 10.36 | 18.14 (dictation) |
| German WER | 6.86 | 7.16 | 8.44 | 8.32 | 6.13 | 10.67 (transcriber) |
| Spanish WER | 5.19 | 5.19 | 5.26 | 5.19 | 8.77 | 4.30 (transcriber) |
| French WER | 10.03 | 10.71 | 12.27 | 13.42 | 12.61 | 8.07 (transcriber) |
| First text | 3.2-4.2 s | 3.2-4.2 s | 2.3-3.4 s | 1.9-3.0 s | 13.1-13.2 s | 11.7 s |
| Finals behind | 2.5-2.7 s | 4.6-6.0 s | 4.0-5.1 s | 3.7-5.1 s | 11.9-13.8 s | 10.1-11.1 s |
| Memory | 0.95 GB | 0.67-0.68 GB | 0.67 GB | 0.67 GB | | |

The ggml build is the most accurate Nemotron Unified row in every language: 0.2 to 0.7 points ahead of the best Core ML tier in Polish, German and French, and level in Spanish. It shows its first text as soon as `@stream-2080` and keeps its finals about half as far behind, for 0.28 GB more memory. Among the Core ML tiers, `@stream-2080` is the most accurate in every language (tied with `@stream-560` in Spanish), and `@stream-560` shows text about a second sooner. The rows that show text sooner still, Apple's dictation and `ggml.nemotron-3.5-asr-streaming-0.6b@q8_0` (1.4 to 2.8 s), make 12% to 30% errors. The wait after the speaker stops is under 0.05 s on every Core ML tier and under 0.1 s through ggml.

In English, on 20 continuous LibriSpeech test-clean passages (2026-12-14), the order of the tiers reverses: the quickest tier is also the most accurate.

| row | WER | First text | Finals behind | Memory |
| --- | --- | --- | --- | --- |
| `@stream-560` | 1.77 | 1.45 s | 0.86 s | 0.67 GB |
| `@stream-1120` | 1.83 | 1.77 s | 1.33 s | 0.67 GB |
| `@stream-2080` | 2.02 | 2.15 s | 2.21 s | 0.67 GB |
| ggml `@q8_0` | 2.02 | 2.18 s | 2.71 s | 0.95 GB |
| `fluid.parakeet-unified@stream-640` | 1.80 | 1.26 s | 0.77 s | 0.66 GB |
| `apple.transcriber` on macOS 27.2.0 | 3.01 | 4.00 s | 3.79 s | 0.02 GB |

`@stream-560` and the English-only Parakeet Unified at its 0.64 s tier are 0.03 points apart, which 20 passages do not separate. No row lost the end of a passage.

## When to choose it

Live captions or dictation in a European language, where text on screen within a few seconds matters more than the last point of accuracy. Choose `ggml.nemotron-labs-unified-asr-0.6b@q8_0` for the fewest errors and the finals closest behind the speaker; choose `@stream-560` when text a second sooner matters more, and `@stream-2080` only when the 0.28 GB matters. In German, Parakeet v3 is 0.7 points more accurate than the ggml build, and in Spanish and French Apple's transcriber is 0.9 and 2.0 points more accurate, but both keep the screen empty for 12 to 13 seconds. In English, `@stream-560` is as accurate as the best English-only live row.

For files, choose another model where one covers your language: `ggml.cohere-transcribe-2.0@q8_0` for the fewest errors in its 14 languages, and GigaAM or the nano build in less memory. Fourteen of the 25 languages are covered by neither Cohere nor GigaAM, among them Czech, Hungarian, Swedish and Ukrainian; there Nemotron Unified competes with Parakeet v3, Canary and Whisper, and none of them is measured in those languages here. In English, the English-only `fluid.parakeet-unified@int8` is 0.5 points more accurate on FLEURS and faster.

## Limits

- **The language is fixed when the model loads.** The Core ML encoder takes the language as an input, so another language means loading the model again, a few seconds from the Core ML cache. With no language the model gets its `auto` prompt and works out the language itself, but does not report which one it heard; that path is not measured.
- **French sessions end short.** Across the 20 French passages the sessions dropped 12 to 54 trailing words, depending on the tier (22 through ggml), and 6 on the Spanish passages at `@stream-2080`.
- **No custom vocabulary.** The vocabulary helper is an English model, and what it does to the other 24 languages is not measured.
- **Not measured yet:** the ggml `@q4_k_m` build live, and the 20 languages beyond English, Polish, German, Spanish and French.
