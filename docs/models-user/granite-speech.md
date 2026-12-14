# Granite Speech

IBM's Granite Speech, in four versions. It takes the top four places of every model measured on audiobook recordings, and sits mid-table on read Wikipedia sentences - so what it is worth depends on what your recordings sound like.

| | |
| --- | --- |
| **Best for** | Clear, prepared English speech: audiobooks, read scripts, narration |
| **Speed** | 12 to 35 times real time, so an hour takes 2 to 5 minutes |
| **Memory** | 2.7 GB to 2.9 GB |
| **Live typing** | No |
| **Subtitles** | Only from the Plus version |

## Languages

English in practice. The models also list French, German, Portuguese, Spanish and, in two of them, Japanese. In German, Spanish and French the fastest version makes 6.0%, 4.1% and 7.1% errors, slightly fewer than the transcriber built into macOS (6.5%, 4.6% and 7.5%), but Cohere Transcribe 2.0 makes about half as many, so there is no reason to choose Granite for those languages. Portuguese and Japanese are not measured.

## Word Error Rate (WER)

Word error rate (WER) is the share of words you would have to fix, so lower is better. Two English test sets here, because they disagree: audiobooks from the [LibriSpeech](https://openslr.org/12/) test-clean split, and read sentences from the [FLEURS](https://huggingface.co/datasets/google/fleurs) dataset.

| | Granite | Parakeet Unified | Built into macOS |
| --- | --- | --- | --- |
| Audiobooks | 1.4% | 1.8% | 2.3% |
| Read sentences | 5.6% | 4.9% | 8.0% |

Both are clear English read aloud. A model that leads on one and not the other is telling you which kind of recording it was trained on, not which is better in general.

## Choosing

**Pick it if** your recordings are audiobook-like and the last half point of accuracy is worth two gigabytes of memory and a few minutes per hour.

**Skip it if** you want one model for everything. Parakeet Unified is within half a point on audiobooks, ahead on ordinary sentences, and runs four to thirteen times faster in under 1 GB.

**Worth knowing**

- Four versions: the fastest is also the most accurate on audiobooks; the Plus version is the only one that can make subtitles; the oldest version is behind the two best on every test and can be ignored.
- **You must tell it the language**; it cannot detect one.
- Neither test set contains meetings, phone calls, strong accents or noisy rooms, which is where most errors really happen.
