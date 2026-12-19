# Quire

A native LaTeX editor for macOS, with AI that writes, edits, reviews and fixes alongside you, using any model you like. Folio's sibling: Folio reads Markdown, Quire writes LaTeX.

## Writing LaTeX

- **Preview on save**: typesets when you save with ⌘S, or any time with ⌘R (latexmk with pdfLaTeX, XeLaTeX or LuaLaTeX), and keeps your place in the PDF. Autosaves don't trigger it.
- **SyncTeX**: ⌘⇧J shows the cursor's line in the PDF; ⌘-click the PDF to jump back to the source.
- **Errors you can act on**: errors and warnings are listed under the editor with line numbers and a red dot in the gutter. Click to jump, or use **Fix with AI**.
- **Editor that knows LaTeX**: syntax colouring, line numbers, auto-closing `{}` `[]` `$$`, `\begin{env}` + ⏎ closes the environment, `\item` continues lists.
- **Completion** of commands (with snippets such as `\frac{}{}`), environments, packages, your `\newcommand`s, `\ref{}` labels and `\cite{}` keys from your `.bib` files.
- Format shortcuts: ⌘B bold, ⌘I italic, ⌘⇧E emphasis, ⌘⇧M inline math, ⌘/ comment. Outline menu to jump between sections, plus a word count.
- Multi-file projects: put `% !TEX root = main.tex` in an included file. Pick the engine with `% !TEX program = xelatex`.
- The PDF is saved next to your `.tex` file. Aux files stay out of the way in `~/Library/Caches/Quire`.

## AI

| | |
|---|---|
| **⌘K Write or edit** | Describe what you want: “turn this into a booktabs table”, “prove this lemma”, “TikZ diagram of a binary tree”. With a selection it rewrites it; without one it writes at the cursor. Quick actions: Improve, Fix grammar, Shorten, Expand, Formal, Clean up LaTeX, Continue. The result appears as a word-level diff to accept (⌘⏎), retry or discard. |
| **⌘⇧R Review** | Comments on writing, maths, LaTeX practice, or a referee-style read. Each comment is anchored to the text (underlined in the editor) and comes with a fix you can apply in one click. |
| **Chat** | Ask about your document. LaTeX in answers can be inserted or replace the selection in one click. |
| **Fix with AI** | Sends the compile error plus the surrounding lines and proposes a minimal fix as a diff. |
| **Autocomplete** | Optional ghost text when you pause at the end of a word or sentence (never in math or comments). Tab accepts, ⌥Tab takes one word, Esc dismisses. Free and on-device with Apple Intelligence; local code models get fill-in-the-middle; cloud models get the saved document as a cached prefix. |

### Always the latest version

When another program changes the open file (an agent in a terminal, git, another editor), Quire shows it within a fraction of a second. Only the changed words are replaced: the caret, scroll position and undo stay, and the changes light up briefly. Unsaved typing is merged with the change. If both touched the same words you see the file's version, with *Use Mine* to take yours back. The PDF follows once the changes pause, also when a chapter, style, image or .bib file it uses changes.

### Your voice, real facts

- **Writing style** (Settings → Writing): add texts you wrote yourself and press *Learn My Style*. Every AI request then carries your style guide, your own rules and the sample passages closest to the text. No training needed, and it works with any model.
- **No AI-speak**: stock phrases (English and Dutch) are found by pattern, not by a model. The AI rewrites them before you see the result, unless you use them in your own texts. Review has a *Sounds like AI* focus for text you already have.
- **Sources** (AI panel → Sources): PDFs, Word, LaTeX, Markdown, text and .bib files, or whole folders, per project. The AI searches them before writing, can read pages, search the document, calculate, and optionally find papers on Crossref (off by default; only search words are sent). Everything else stays on the Mac, unless you use a cloud model.
- **Checks**: each edit shows the passages it is based on and warns about figures that appear nowhere, sentences the sources contradict, and unknown \cite or \ref keys. Review has *Facts against my sources*.

### Any model

Settings → Models. Add as many as you like, then choose which one does writing, review and autocomplete:

- **Apple Intelligence**: the on-device model in macOS 26. Free, private, no key; the default for autocomplete
- **Anthropic**: Claude Opus 5.5, Sonnet 5.5, Haiku 5.5
- **OpenAI-compatible**: OpenAI, OpenRouter, Mistral, Groq, DeepSeek, Together, and local servers like **Ollama**, **LM Studio**, vLLM (for autocomplete, `qwen3:30b-a3b-instruct-2507-q4_K_M` is fast and good on a Mac with 32 GB or more; use an Instruct model, not a Thinking one. Models that support it get fill-in-the-middle)
- **Google Gemini**
- **Any command-line tool** that reads a prompt on stdin, for example `claude -p` (uses your Claude subscription, no API key), `llm`, `ollama run …`

“Fetch list” shows the models a provider offers. API keys are kept in the macOS Keychain.

## Install

Requires macOS 26 and a TeX distribution ([MacTeX](https://tug.org/mactex/) or BasicTeX). Building needs Xcode, which compiles the icon (`Resources/AppIcon.icon`, editable in Icon Composer).

```sh
./build.sh            # → build/Quire.app
./build.sh --install  # also copies it to ~/Applications
```

Open files with right-click → **Open With → Quire**, or `open -a Quire paper.tex`.

## Development

`sample/` has a paper (with a `.bib`) and two broken files for checking error handling.

- `QUIRE_SNAPSHOT_DIR=/dir` writes PNGs of each window a few seconds after launch. Add `QUIRE_DEMO=ai` to fill the AI views with sample content.
- `QUIRE_DEMO=disk` on a copy of a document with paragraphs MARK10–MARK99 and `deel/hoofdstuk.tex` tests changes by other processes while typing and saving.
- `QUIRE_DEMO=ground` with `QUIRE_DATA_DIR`, `QUIRE_ASK` and optionally `QUIRE_SAMPLES` tests style, sources and checks on the opened file with the real models.
- `QUIRE_AI_TEST=file.tex` runs a review and an edit with the review model, prints the results and quits. Set `QUIRE_AI_KIND` and `QUIRE_AI_BASE` to point it at another provider or a mock server.

## License

MIT
