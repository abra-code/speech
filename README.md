# speech

A macOS command-line tool for speech to text. One binary, one engine protocol,
one output format, whatever model is doing the work.

It is built to answer a question that cannot be answered by reading benchmarks:
for *your* language, on *your* Mac, with *your* recordings, which speech model
is actually worth the download? So the first thing it can do is measure - WER,
CER, real-time factor and peak memory against a reference corpus - and every
model it later offers has to earn its place against Apple's built-in engines,
which are free, already installed, and better than most people expect.

The Apple engines, the FluidAudio, transcribe.cpp and MLX engines, the model
store, the inventory, the scorer, the decoder, the event protocol, the
evaluation harness, live microphone capture, live sessions for every row that
can stream and voice-activity segmentation are all in place. Speech.app is
built on this tool and ships separately. Post-processing and diarization are
not here yet.

**[See how Speech.app and this tool work - an interactive presentation](https://abracode.com/Projects/Speech/)**

## Build

    ./build.sh              # produces build/speech (arm64, ad-hoc signed), with
                            # CTranscribe.framework and speech-catalog/ beside it,
                            # from the committed versions, listing newer ones (see below)
    ./build.sh --update     # the same, after moving the dependencies to their newest releases
    ./build.sh --no-update  # the same as the default, without checking for newer versions
    ./test.sh               # builds what is pinned (--no-update), runs the unit
                            # tests and the CLI smoke tests
    ./build-speech-mlx.sh   # optional: produces build/speech-mlx, for the mlx.* rows

Deployment target macOS 15, still set by `fluid.canary-1b-v2@int4`: its int4
weight payloads need CoreML's macOS 15 runtime and no other precision is
published for that model. That row is no longer listed (see Engines below) but
its engine is still built and still runs from an id typed in full, so the floor
stays. Nothing else needs it - FluidAudio itself declares macOS 14 and has no OS
gate in any engine used here. The Apple engines need macOS 26, are weak
linked, and report why when they are unavailable. arm64 only: FluidAudio's sources use Float16, which is
unavailable on x86_64 macOS, and its CoreML pipelines want the Neural Engine in
any case.

Two dependencies: FluidAudio, which brings the Parakeet, Canary and Nemotron
CoreML pipelines; and transcribe.cpp, built from source as the `CTranscribe`
binary target from the release pinned in `patches/transcribe.cpp/PIN`. Both need
the network on the first build.

`build.sh` and `build-speech-mlx.sh` build the Swift package versions the
committed `Package.resolved` files pin, so what is built is what was tested.
Before every build each checks for newer releases its manifest's range allows
(`tools/update-packages.sh --check`), puts the pins back, and lists what would
move again at the very end of the run, so a newer release is never missed. Pass
`--update` to move to them (`tools/update-packages.sh` without `--check`): it
prints what moved, names any direct dependency whose newest release a range
still blocks, and rewrites the version strings the binaries report; the change
shows up as a diff to test, review and commit before a release. Pass
`--no-update` to skip the check, for example offline or to reproduce a recorded
measurement. A check or an update that fails, offline for instance, leaves the
pins as they were and the build goes on with them, with a warning at the end.

transcribe.cpp is built rather than downloaded because a fix `speech` depends
on, for the Parakeet streaming commit freeze, is in no published release.
`build.sh` runs `tools/vendor-transcribe.sh`, which clones the pinned tag, applies the patches
in `patches/transcribe.cpp/` and builds `vendor/TranscribeCpp.xcframework`; that
needs cmake and Xcode (ninja is used if it is there), takes a few minutes on a
cold tree, and is a no-op afterwards until the pin or a patch changes. By default
`build.sh` builds the pinned release, and a newer published release is reported
in a banner when that script finishes and again at the very end of the build,
after the Swift log. `--update` moves transcribe.cpp to its newest release, and
the pin with it once the framework builds. A patch that stops applying - or that
the release already carries - fails the build instead of dropping the fix
silently, as does a vendored Swift wrapper that does not match the release; the
pin then stays where it was, and a build without `--update` builds it. `swift
build` on its own does not work until that script has run once, since `vendor/`
is not committed.
Beyond them `build/speech` needs no Python, no ffmpeg and no package manager:
audio decoding is AVFoundation and the Apple engines are the system's own
frameworks. The measuring tools under `tools/` are Python, and the optional MLX
helper wants XcodeGen and Apple's Metal toolchain, but neither is on the path to
the binary.

The optional `speech-mlx` helper has its own dependencies - mlx-audio-swift on
mlx-swift, versions in its project's `Package.resolved` - and its own project,
deliberately off the main binary's dependency graph. `speech` builds, tests and ships without it; the `mlx.*` rows
then report `unavailable` with a reason rather than disappearing.

## Usage

    speech <verb> [options] [arguments]

Diagnostics go to stderr; the transcript goes to stdout. Exit status is 0 on
success, 1 on a runtime error, 2 on a usage error or an engine that cannot run
here, and 3 when a model is not installed.

| Verb | Description |
| --- | --- |
| `info` | The machine, the models directory, engine availability, Apple locales supported and installed |
| `engines` | The engines in this build with their capability flags |
| `catalog` | Every way this build can run speech recognition, as text, JSON or TSV |
| `models install-locale <bcp47>` | Install Apple's speech assets for a locale |
| `models download/list/status/delete` | The model store |
| `models add <owner/repo>` | Register a transcribe.cpp model the catalog does not describe: download it, load it, and record what it can do ([docs/catalog.md](docs/catalog.md)) |
| `transcribe <media>` | Transcribe an audio or video file to txt, srt, vtt or json |
| `stream` | Transcribe the microphone live, optionally refining each utterance with a second engine |
| `record <file>` | Record the microphone into a wav, aiff, caf or m4a file, for transcribing later |
| `eval` | Score a model against a manifest: WER, CER, RTFx, peak memory |
| `export <json>` | Convert a saved transcript to another format without re-transcribing |
| `decode <media>` | Write the 16 kHz mono wav every engine would receive |

`notices` is not implemented yet; it refuses with a reason rather than
pretending not to exist.

Global options: `--json` (JSONL events on stdout, see [docs/protocol.md](docs/protocol.md)),
`--models-dir <path>`, `--log <path>`, `--verbose`.

### Examples

    speech info
    speech models install-locale pl-PL
    speech models add handy-computer/granite-speech-4.1-2b-gguf --quant q4_k_m
    speech transcribe interview.mov --model apple.transcriber --format srt -o interview.srt
    speech transcribe notes.m4a --model apple.dictation --language pl-PL
    speech stream --model apple.transcriber --language en-US
    speech stream --model apple.transcriber --refine apple.dictation --language en-US
    speech --json transcribe talk.mp3 --model apple.transcriber | jq -r 'select(.type=="segment.final").text'
    speech eval --model apple.dictation --manifest ~/Corpora/fleurs/pl_pl/manifest.tsv --limit 200 --report Private/eval

## Supported input

Anything AVFoundation opens: wav, aiff, caf, flac, m4a, mp3, mov, mp4, m4v. A movie's
audio is decoded from all of its audio tracks, mixed down to 16 kHz mono. webm,
mkv, ogg and opus are reported as unsupported rather than half-handled.

Every engine is handed byte-identical audio, decoded once by AVFoundation. That
is what makes a WER comparison between two engines mean anything, and it is why
even the Apple engines - which would happily open the original file themselves -
are fed a wav written from the same samples.

## Measuring

A manifest is a UTF-8 TSV with no header:

    audio_path <TAB> reference_text [<TAB> language]

`tools/fetch-fleurs.sh pl_pl en_us de_de` downloads [FLEURS](https://huggingface.co/datasets/google/fleurs)
test splits (CC-BY-4.0, no account needed) and writes a manifest for each.
`tools/make-manifest.sh <folder>` pairs recordings with same-basename `.txt`
references. `tools/fetch-librispeech.sh` downloads the [LibriSpeech](https://openslr.org/12/)
test-clean and test-other splits (CC-BY-4.0, about 350 MB each) into
$SPEECH_CORPUS_DIR/LibriSpeech and writes a manifest for each. Public sets
rank models; your own recordings decide.

`tools/language-battery.py` runs the whole matrix for one or more languages:
every transcriber row whose loaded model claims the language, against that
language's FLEURS split - or, for `librispeech-test-clean` and
`librispeech-test-other`, against that LibriSpeech split in English.
Resumable at the cell so a multi-day run survives being interrupted. It picks
the models from `speech catalog --json` rather than a list, so a new catalog
row joins the matrix by existing. Cells go to
`Private/language-battery/macos-<version>`, one directory per macOS version:
Apple's two engines ship with the system, so measuring again after a macOS
update adds a battery beside the old one instead of replacing it.

    tools/language-battery.py --list                 # the 102 FLEURS languages, and who claims each
    tools/language-battery.py --plan cs_cz uk_ua     # the cells, the downloads, the hours
    tools/language-battery.py --caffeinate --download cs_cz uk_ua
    tools/language-battery.py --plan librispeech-test-clean   # English-only second corpus

`--live` measures the live path instead: `speech eval --live` on every row that
can stream, with each row's audio played at the speed it was spoken, so a cell
costs the length of its audio. Its cells and table go to
`Private/live-battery/macos-<version>` and add the median time to first partial, final lag and finish time, and the
words a session lost at the end. Single sentences are the easy case for a live
session, so the corpus to use is `librispeech-continuous-test-clean`: minute-long
passages of one reader, joined from consecutive utterances of a LibriSpeech
chapter by `tools/make-continuous-corpus.py`, which the battery runs on demand.
The three `fluid.nemotron-multilingual` chunk tiers report no language list and
need `--wildcard`.

    tools/language-battery.py --plan --live --wildcard librispeech-continuous-test-clean
    tools/language-battery.py --caffeinate --live --wildcard librispeech-continuous-test-clean

`tools/battery-report.py` turns a finished battery into
[docs/benchmarks/](docs/benchmarks/README.md): the models ranked by error rate
within each corpus, the machine and the dependency versions that produced them,
and every field of every cell as a TSV. What is published there is one M5, and
the accuracy half of it is the half that travels to another Mac.

Scoring normalizes to NFC, lowercases in the reference language's locale, and
replaces punctuation and symbols with spaces - keeping an apostrophe that sits
between two letters, and folding the typographic form onto the ASCII one, so
that a recognizer is not charged for its typography. For languages written
without spaces between words - Chinese, Japanese, Thai and the like - CER also
ignores spaces, because FLEURS puts a space between every Han character while
engines write natural text; WER means nothing there. Numbers are **not**
normalized, which is why the FLEURS tooling takes the spelled-out
`transcription` column.

Corpus WER is total edits over total reference words, not the mean of per-row
rates. A run that scored no rows exits 1 rather than reporting 0.00%.

## Engines

See [docs/engines.md](docs/engines.md) for the capability flags and
[docs/catalog.md](docs/catalog.md) for the inventory; `speech catalog` prints it.
Four engine families: the two Apple modules (`apple.transcriber`,
`apple.dictation`; macOS 26 and up), thirteen FluidAudio CoreML rows (`fluid.*`),
twenty-one GGUF rows through transcribe.cpp (`ggml.*`), and five MLX rows
(`mlx.*`). The first three are compiled in; the MLX rows run in a separate
`speech-mlx` process and are the one family a build can be missing, which
[docs/mlx-helper.md](docs/mlx-helper.md) specifies.

### One row is built but not listed

`fluid.canary-1b-v2@int4` is the fourteenth FluidAudio row. The engine is still
compiled in and an id typed in full still downloads, loads and transcribes, but
the row is absent from `speech catalog` and `speech engines` so that nothing
offers it. It was measured against `ggml.canary-1b-v2@q4_k_m`, which is the same
NVIDIA weights quantized to 4 bits as a GGUF, over the whole of FLEURS per
language (macOS 27.0.1, speech 0.2.1, October 2026):

| language | int4 WER | q4_k_m WER | int4 RTFx | q4_k_m RTFx |
| --- | --- | --- | --- | --- |
| de_de | 6.93 | 4.59 | 8.3 | 63.6 |
| en_us | 6.39 | 5.04 | 8.1 | 60.2 |
| es_419 | 6.04 | 3.09 | 8.1 | 62.8 |
| pl_pl | 11.80 | 7.18 | 6.5 | 54.2 |

Those are M5 figures, on the hardware where the conversion works. On M1 and M1
Pro the CoreML runtime fails to compile part of the graph for the Neural Engine
("ANECCompile() FAILED"), takes 85 minutes to give up, and then runs 88% of each
decoder step on a single BNNS thread: RTFx 3.7 and 3.4 GB of peak memory, where
the GGUF row measures 36.3 and 0.89 GB on the same machine. The two M1-class
machines produced byte-identical Neural Engine figures, so this is a property of
that ANE generation and that conversion, not of one Mac. FluidAudio labels the
conversion beta; if a later one fixes it, the row can come back.

Live mode is documented in [docs/live.md](docs/live.md) and covers fourteen rows
across three engines; `speech engines` marks every row that can stream with a
`live` flag.

## Security and trust

- **A model file is trusted like code.** Model weights, tokenizers and their configuration are parsed by speech, transcribe.cpp, MLX and FluidAudio with your rights and without a sandbox. `speech models add` downloads and loads a file from whatever repository you name; add only models from publishers you trust.
- **What a download is checked against.** speech's own downloader (the `ggml` and `mlx` rows) asks Hugging Face (`https://huggingface.co`, an address fixed in the program), follows redirects only to https, and installs a file only when its length matches the size the repository listing gave (or, when the listing gives none, the size the server declared). The bytes are not compared with a hash, so a model is as trustworthy as the repository and the connection it came from. `fluid` rows are downloaded by FluidAudio with its own checks, from the same address, which speech hands it. Where a redirect may lead is left to FluidAudio.
- **No environment variable changes which server a model is downloaded from.** `HF_ENDPOINT`, which earlier versions followed, and FluidAudio's `REGISTRY_URL` and `MODEL_REGISTRY_URL` are not used; speech says so on standard error when one is set. FluidAudio does take a proxy from `https_proxy` and `http_proxy` for its downloads, which stay https to Hugging Face through it.
- **Environment variables that change where other things come from:** `SPEECH_MLX_BIN` (the helper program speech starts for `mlx` rows), `SPEECH_CATALOG_DIR` and `SPEECH_BUILTIN_CATALOG_DIR` (the catalog, which names the repository of every model), and `SPEECH_MODELS_DIR` (the model store that files are loaded from). Whoever sets them chooses the models or the program that runs.
- **Sign-in.** speech's own downloader never sends a token. FluidAudio sends a Hugging Face token from `HF_TOKEN`, `HUGGING_FACE_HUB_TOKEN` or `HUGGINGFACEHUB_API_TOKEN` with its requests to `https://huggingface.co` when one is set in the environment.
- **The microphone permission belongs to the application that starts `speech`** (Terminal, an editor, Speech.app), not to `speech` itself: macOS asks once for that application.
- **A transcript is untrusted text.** It says whatever was spoken or played into the microphone. Treat it as data wherever it goes next, above all before typing it into another application or handing it to a language model as part of a prompt.

## Documentation

| Document | What is in it |
| --- | --- |
| [docs/engines.md](docs/engines.md) | Every backend, its capability flags, what it costs and why it is shaped the way it is |
| [docs/benchmarks/](docs/benchmarks/README.md) | Every model measured against every corpus it claims, ranked by accuracy, with the machine and versions that produced the numbers |
| [docs/catalog.md](docs/catalog.md) | What the model inventory reports, field by field, and why it ranks nothing |
| [docs/models-user/](docs/models-user/) | One short page per model family, written for whoever is choosing one: languages, what it is good at, what it cannot do. This is the text Speech.app ships and shows beside a model. A page named for a model id rather than a family describes that row alone, which is how Apple's long-form and dictation engines get one each |
| [docs/models-dev/](docs/models-dev/) | The same families in full: every measured row, the trade-offs between builds, and the limits behind the summaries |
| [docs/models.catalog.tsv](docs/models.catalog.tsv) | The inventory itself, exported from `speech catalog --tsv` and diffed by `test.sh`, which fails when it is stale |
| [docs/protocol.md](docs/protocol.md) | The `--json` event stream: every event kind and every field |
| [docs/live.md](docs/live.md) | How a live microphone session is driven, what each engine family demands of it, and how a run stops |
| [docs/mlx-helper.md](docs/mlx-helper.md) | The `speech-mlx` wire format, whose examples the test suite parses |

## License

Apache-2.0. See [LICENSE](LICENSE).
