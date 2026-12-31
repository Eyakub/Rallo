# 0026 — tinyasr engine for Bangla voice typing

- **Status:** accepted (user, 2027-01-01, after trying it on their own recordings)
- **Date:** 2027-01-01
- **Related:** 0013 (voice typing), 0014 (Whisper engine), 0025 (Parakeet engine)

## Context

Whisper large-v3 turbo, the only on-device Bangla choice so far, writes Bangla badly (often in
Hindi script or with broken letters) and takes over 3 s per phrase.
[tinyasr](https://github.com/dkaraush/tinyasr) is a small Rust recognizer with a 38 MB Bangla
model. Benchmark on an Apple M4, FLEURS test clips, models loaded once, median time:

| | tinyasr | Whisper turbo 16-bit | Parakeet v2 |
|---|---|---|---|
| Bangla, 50 clips: words wrong | **15.2%** | 95.6% | — |
| Bangla, 4–9 s clip | **259 ms** | 3,423 ms | — |
| English, 60 clips: words wrong | 8.8% | 6.1% | **4.8%** |
| Peak memory, Bangla | **174 MB** | 1,914 MB | — |

Cut into segments the way Rallo does it, the same 50 Bangla clips give 15.4% words wrong.

Whisper's settings aren't the cause: timestamps, beam search and flash attention off all stayed
above 100% words wrong on a 5-clip probe.

## Decision

1. **A Bangla-only engine**, "Bangla (tinyasr), on this Mac", stored as `"tinyasr"` under
   `voiceEngine`. English stays with Parakeet and Whisper, which are more accurate. The default
   doesn't change. The Language picker is hidden and the session always uses `"bn"`.
2. **Vendored source** in `vendor/tinyasr`, commit `c2e03f26442ab2e4b9e14c3919a85eede2f86d84`,
   `src/` unmodified. The crates.io release (0.1.0) is GPL-3.0-or-later, and Rallo is MIT; this
   commit is Apache-2.0. A git dependency would make every fresh build and CI run fetch the 2 GB
   repository.
3. **Linked through `rallo-ffi`** as a normal crate, so the app keeps one Rust runtime (the
   problem 0025 §2 avoids).
4. **Model pinned and downloaded on request** from that commit on GitHub to
   `~/.cache/tinyasr/<commit>/`: the Bangla recognizer and Silero VAD. The SHA-256 is checked
   packed and unpacked, and again once per launch before loading. Uninstall leaves it, as it
   leaves the other voice models.
5. **700 ms of silence is added on both sides** of each segment. `SpeechSegmenter` cuts close to
   the speech, and without room the model tends to end sentences with "...".
   A segment that gives no text is tried again with 400 ms, then 1000 ms: 1 of 75 test segments
   (2.9 s of clear speech) came back empty at 700 ms and was recognized at other offsets.
6. **Repeated Bangla words are kept.** The stutter cleanup dropped the second word of "আস্তে
   আস্তে", which is normal grammar. The fix is in `VoiceText.tidy`, so it applies to Bangla from
   every engine.

## Known limits

- English words mixed into Bangla come out in Bangla letters, and product names can be misheard.
- Words to recognize aren't used.

## License

tinyasr moved from GPL-3.0 to Apache-2.0 on 2026-12-29. Its maintainer confirmed that the outside
contributors agreed ([#143](https://github.com/dkaraush/tinyasr/issues/143), closed; checked
2027-01-01).

## Updating

Replace `vendor/tinyasr/src` and `LICENSE` from the new commit, update the commit in
`vendor/tinyasr/Cargo.toml` and `BanglaModel.swift`, and re-pin the model sizes and hashes.
