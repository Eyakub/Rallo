//! Bangla speech recognition with tinyasr (0026). It is linked here, not as
//! its own static library, because the app can hold only one Rust runtime.

use std::sync::Arc;

use tinyasr::{DEFAULT_BEAM, Models, Transcription, Word};

/// Silence added on both sides, in samples at 16 kHz (700, 400 and 1000 ms):
/// segments are cut close to the speech, and without room the model ends
/// sentences with "...". The later ones are tried only when a segment gave no
/// text: now and then the model returns nothing for clear speech, and a
/// different offset brings it back.
const PADDINGS: [usize; 3] = [11_200, 6_400, 16_000];

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum BanglaError {
    #[error("{message}")]
    Failed { message: String },
}

/// The loaded recognizer and voice-activity models. Read-only once loaded.
#[derive(uniffi::Object)]
pub struct BanglaRecognizer {
    models: Models,
}

#[uniffi::export]
impl BanglaRecognizer {
    /// `model` is the uncompressed bn.tzf, `vad` is silero_vad.onnx. Callers verify both files first.
    #[uniffi::constructor]
    pub fn load(model: String, vad: String) -> Result<Arc<Self>, BanglaError> {
        let mut models =
            Models::load_file(model, vad).map_err(|message| BanglaError::Failed { message: message.to_owned() })?;
        models.set_threads(4);
        Ok(Arc::new(Self { models }))
    }

    /// 16 kHz mono samples to text; "" when no speech is found. Blocks while it runs.
    pub fn transcribe(&self, samples: Vec<f32>) -> Result<String, BanglaError> {
        for padding in PADDINGS {
            let silence = vec![0.0; padding];
            let mut run = Transcription::new(&self.models, "bn", DEFAULT_BEAM)
                .map_err(|message| BanglaError::Failed { message: message.to_string() })?;
            run.push(&silence);
            run.push(&samples);
            run.push(&silence);
            run.finish();
            let words: Vec<Word> = run.flatten().collect();
            if !words.is_empty() {
                return Ok(text(&words));
            }
        }
        Ok(String::new())
    }
}

/// Words joined with spaces, without the "." the model sometimes adds after a sentence end ("করো।.").
fn text(words: &[Word]) -> String {
    let mut out = String::new();
    for word in words {
        if !out.is_empty() && !word.join {
            out.push(' ');
        }
        out.push_str(&word.text);
    }
    for end in ['।', '?', '!'] {
        out = out.replace(&format!("{end}."), &end.to_string());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn word(text: &str, join: bool) -> Word {
        Word { text: text.to_owned(), start: 0.0, end: 0.0, join }
    }

    #[test]
    fn joins_words_and_drops_the_stray_period() {
        assert_eq!(text(&[]), "");
        assert_eq!(text(&[word("কাজ", false), word("করো।.", false)]), "কাজ করো।");
        assert_eq!(text(&[word("কেন?.", false), word("ঠিক", false), word("আছে।", true)]), "কেন? ঠিকআছে।");
        assert_eq!(text(&[word("it", false), word("works.", false)]), "it works.");
    }

    #[test]
    fn missing_model_is_an_error() {
        assert!(BanglaRecognizer::load("/nonexistent/bn.tzf".into(), "/nonexistent/vad.onnx".into()).is_err());
    }
}
