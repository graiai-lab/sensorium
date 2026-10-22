#!/usr/bin/env python3
"""Write YouTube subtitles (SRT) for the take-16 cut's narration.

Each narration clip's words come from its word-timed transcript
(tool/transcribe_narration.py), shifted to the clip's place in the cut by
build_cut_take16.out_time. A per-window transcript covering the clip is
preferred over the whole-file one: large-v3 garbles long files after about
four minutes. The text is SAID: what Grey said, word for word (he departs
from review/demo_script_take14.txt in places), punctuated; whisper supplies
only the timing, word by word, and must agree on the word count.

The visit itself is not subtitled: its transcript is on screen.

Usage:
    python3 tool/build_subtitles_take16.py
"""

import sys
from pathlib import Path
from typing import List
from typing import Tuple

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_cut_take16 import EDL  # noqa: E402
from build_cut_take16 import OUT  # noqa: E402
from build_cut_take16 import out_time  # noqa: E402

TX_DIR = OUT.parent / 'narration' / 'transcripts'
SRT = OUT.with_suffix('.srt')
MAX_CHARS = 42  # per cue, one line
SAID = {
    'hook': "Every clinical scribe on the market sends your patient's "
            "conversation to someone else's server. But this one doesn't.",
    'intro': 'This is Sensorium, running on an ordinary Android phone. It '
             'writes a note from a recorded visit, from a dictation, or from '
             'changes you dictate to a note that you already have. It also '
             'gives feedback after a simulated code.',
    'colors': 'The colors you see just help break the audio into readable '
              "chunks for display purposes. The app isn't claiming to know "
              "who's speaking. Speech recognition runs on the phone. Running "
              "it in airplane mode wouldn't change a thing.",
    'stakes': 'AI scribes went from novelty to standard of care in three '
              'years. But where the audio goes, how long it lives, and who '
              'can touch it is a question buried in terms of service. And we '
              "don't think it should be.",
    'howitworks': 'Under the hood, three different speech recognition models '
                  'turn the conversation into a transcript, and a compact '
                  'language model writes the note from it. All of it done on '
                  'the phone.',
    'no_vendor': "With Sensorium, there's no account with a transcription "
                 'vendor, no business associate agreement with a model '
                 'provider, no audio uploaded, no transcript retained by a '
                 'third party. Listening, transcribing, and writing: all of '
                 'it runs on hardware you can hold.',
    'why_this_model': 'Before we chose this model, we tested thirteen small '
                      'language models on real clinical transcripts. This '
                      'was the only one that never invented a clinical '
                      'finding.',
    'reveal': 'And there it is: a complete admission history and physical. '
              'Every vital and every troponin taken directly from the '
              'conversation.',
    'closer': "Your patient's voice never left the room. Neither did their "
              'chart.',
}

Word = Tuple[float, float, str]


def load_words(path: Path) -> List[Word]:
    """Read a words.tsv (start, end, word)."""
    rows = path.read_text().splitlines()[1:]
    return [(float(a), float(b), w) for a, b, w in (r.split('\t') for r in rows)]


def words_for(src: Path, start: float, end: float) -> List[Word]:
    """The clip's words, from the narrowest transcript that covers it."""
    best = None
    for tsv in sorted(TX_DIR.glob(f'{src.stem}*.words.tsv')):
        tag = tsv.name[len(src.stem):-len('.words.tsv')]
        if tag and not tag.startswith('_'):
            continue  # another source file (…21b against …21)
        if tag:
            lo, hi = (float(x) for x in tag[1:].split('-'))
            if not (lo <= start and end <= hi):
                continue
            span = hi - lo
        else:
            span = float('inf')
        if best is None or span < best[0]:
            best = (span, tsv)
    if best is None:
        raise SystemExit(f'no transcript covers {src.name} {start}-{end}')
    words = []
    for a, b, w in load_words(best[1]):
        if b <= start + 0.1 or a >= end:
            continue  # whisper starts a first word early, in the silence
        if w.startswith('.') and words:  # 'A' '.I.'s' is one word, AI's
            words[-1] = (words[-1][0], b, words[-1][2] + w)
            continue
        words.append((max(a, start), min(b, end), w))
    return words


def timed(name: str, words: List[Word]) -> List[Word]:
    """SAID's words for this clip, on whisper's word times.

    Whisper may run on past the clip into the next take's "Line N" label;
    those trailing words are dropped. Fewer whisper words than said is an
    error: the timing would drift.
    """
    said = SAID[name].split()
    if len(words) < len(said):
        raise SystemExit(f'{name}: whisper has {len(words)} words, said {len(said)}')
    return [(a, b, w) for (a, b, _), w in zip(words, said)]


def cues(words: List[Word], shift: float) -> List[Tuple[float, float, str]]:
    """Group words into one-line cues, breaking after sentences."""
    out, cur = [], []
    for w in words:
        text = ' '.join(x[2] for x in cur + [w])
        if cur and len(text) > MAX_CHARS:
            out.append(cur)
            cur = []
        cur.append(w)
        if w[2][-1] in '.?!:':
            out.append(cur)
            cur = []
    if cur:
        out.append(cur)
    return [(c[0][0] + shift, c[-1][1] + shift, ' '.join(x[2] for x in c))
            for c in out]


def stamp(t: float) -> str:
    """SRT time, HH:MM:SS,mmm."""
    ms = int(round(t * 1000))
    return f'{ms // 3600000:02}:{ms // 60000 % 60:02}:{ms // 1000 % 60:02},{ms % 1000:03}'


def main() -> int:
    """Write the SRT beside the cut."""
    all_cues = []
    for clip in EDL:
        words = timed(clip.name, words_for(clip.src, clip.start, clip.end))
        shift = out_time(clip.at) - clip.start
        all_cues += cues(words, shift)
        print(f'{clip.name}: {len(words)} words', flush=True)
    with open(SRT, 'w') as fh:
        for i, (a, b, text) in enumerate(all_cues, start=1):
            fh.write(f'{i}\n{stamp(a)} --> {stamp(b)}\n{text}\n\n')
            fh.flush()
    print(f'{len(all_cues)} cues -> {SRT}', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
