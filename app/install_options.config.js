// Single source of truth for Monadic Chat install options.
//
// What lives here:
//   - The canonical list of optional Python container packages
//     (PYOPT_*, IMGOPT_*, INSTALL_LATEX) — each with the env name,
//     the matching HTML checkbox id, and a default English label.
//   - The name finder (Privacy container) and Extractor language code lists.
//   - "Always-installed" languages that the UI pins as
//     `checked disabled` (English baseline for both Privacy and
//     Extractor).
//
// What does NOT live here (intentional):
//   - The settings window — `app/settings.html` has its own checkbox
//     markup and its own env-key → checkbox-id table (`pyKeys`); keep
//     it in step with this file by hand.
//   - Dockerfile ARG declarations / `RUN if [ ... ]` blocks. The
//     Dockerfile remains the build-time contract; this file describes
//     the runtime UI ↔ env wiring. Adding a new option requires two
//     coordinated edits (this file + the Dockerfile); the doc at
//     `docs_dev/install_options_ssot.md` is the checklist.
//   - i18n labels — `docker/services/ruby/public/js/i18n/translations.js`
//     owns those. This file's `label` is the English fallback only.
//
// File format note: this is a plain CommonJS module, `require()`'d by
// Electron's `app/main.js`.
'use strict';

// Python container build-time options. Each entry maps:
//   id    → HTML element id (`<input id="..."/>`)
//   env   → env var written to ~/monadic/config/env (also the
//           Dockerfile ARG name that monadic.sh passes via --build-arg)
//   label → English fallback when no i18n key is set
//   group → 'python' (Python Libraries CPU), 'system' (apt),
//           'music' (Music Tutor requirement), 'tools' (CLI utilities)
const PYTHON_OPTIONS = Object.freeze([
  Object.freeze({ id: 'install-latex',        env: 'INSTALL_LATEX',       label: 'LaTeX (minimal set for diagrams)', group: 'system' }),
  Object.freeze({ id: 'pyopt-nltk',           env: 'PYOPT_NLTK',          label: 'nltk',                              group: 'python' }),
  Object.freeze({ id: 'pyopt-spacy',          env: 'PYOPT_SPACY',         label: 'spaCy (3.7.5)',                     group: 'python' }),
  Object.freeze({ id: 'pyopt-gensim',         env: 'PYOPT_GENSIM',        label: 'gensim',                            group: 'python' }),
  Object.freeze({ id: 'pyopt-mediapipe',      env: 'PYOPT_MEDIAPIPE',     label: 'mediapipe (CPU)',                   group: 'python' }),
  Object.freeze({ id: 'pyopt-transformers',   env: 'PYOPT_TRANSFORMERS',  label: 'transformers (CPU only)',           group: 'python' }),
  Object.freeze({ id: 'pyopt-plotly-static',  env: 'PYOPT_PLOTLY_STATIC', label: 'Plotly static images (kaleido + Chromium)', group: 'python' }),
  Object.freeze({ id: 'pyopt-jupyterlab',     env: 'PYOPT_JUPYTERLAB',    label: 'JupyterLab',                        group: 'python' }),
  Object.freeze({ id: 'pyopt-librosa',        env: 'PYOPT_LIBROSA',       label: 'librosa + madmom',                  group: 'music' }),
  Object.freeze({ id: 'imgopt-imagemagick',   env: 'IMGOPT_IMAGEMAGICK',  label: 'ImageMagick (convert/mogrify)',     group: 'tools' })
]);

// Name finder (Privacy container) language codes. English is mandatory (always enabled)
// and pinned `checked disabled` in the HTML; the others are opt-in.
// PRIVACY_LANGS is a RUNTIME setting: every supported spaCy model is
// baked into the privacy image, and the selection controls which models
// the server loads (compose injects it as PRIVACY_LANGS_RUNTIME).
// Adding a new language: add it to the privacy service's
// language_map.json (bakes the model), append it here, add an HTML
// checkbox row in `app/settings.html`, and add the translation strings.
const PRIVACY_LANG_BASE = Object.freeze(['en']);
const PRIVACY_LANG_OPTIONAL = Object.freeze(['de', 'es', 'fr', 'it', 'ja', 'nl', 'pt', 'zh']);

// Extractor (Library Quality Pack) OCR language codes. English
// is the foundational layer (Latin alphabet appears in nearly every
// document regardless of dominant language) and is pinned `checked
// disabled`. The others are opt-in once the master toggle is on.
// EXTRACTOR_LANGS is likewise a runtime setting (compose injects it as
// EXTRACTOR_LANGS_RUNTIME); the image content does not depend on it.
const EXTRACTOR_LANG_BASE = Object.freeze(['en']);
const EXTRACTOR_LANG_OPTIONAL = Object.freeze(['ja', 'zh', 'ko']);

// Helpers used by app/main.js and (via node -e) by monadic.sh.
const ENV_KEYS_PYTHON = Object.freeze(PYTHON_OPTIONS.map(o => o.env));

module.exports = Object.freeze({
  PYTHON_OPTIONS,
  ENV_KEYS_PYTHON,
  PRIVACY_LANG_BASE,
  PRIVACY_LANG_OPTIONAL,
  PRIVACY_LANG_ALL: Object.freeze([...PRIVACY_LANG_BASE, ...PRIVACY_LANG_OPTIONAL]),
  EXTRACTOR_LANG_BASE,
  EXTRACTOR_LANG_OPTIONAL,
  EXTRACTOR_LANG_ALL: Object.freeze([...EXTRACTOR_LANG_BASE, ...EXTRACTOR_LANG_OPTIONAL])
});
