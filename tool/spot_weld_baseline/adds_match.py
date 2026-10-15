"""Phrase matching and section splitting shared by the spot-weld ADD builder and scorer.

A requirement is met when one of its any-of phrases occurs MORE often in its
target sections of the edited note than in the same sections of the prior.
Counting rather than presence means an unchanged prior meets nothing, and a
phrase the prior already had in that section cannot be met by copying it.

Phrases match case-insensitively, at a word start (so 'ENT' does not match
inside 'patient'), as a prefix (so 'rheumatolog' matches 'rheumatology');
a phrase ending in a digit must also end at a non-digit (so '70' does not
match inside '170').
"""
import re

# Reference section key -> header words the drafts use, read off the
# turn files of every note type with drafts: follow-up 'Interval History',
# the others 'History of Present Illness'; 'Reason for Visit', 'Reason for
# Admission'; the ED's three extra sections.
SECTION_HEADERS = {
    'reason': ('reason for',),
    'hpi': ('interval history', 'history of present illness'),
    'pmh': ('past medical history',),
    'meds': ('medications',),
    'social': ('social history',),
    'family': ('family history',),
    'ros': ('review of systems',),
    'exam': ('physical exam',),
    'data': ('data',),
    'ap': ('assessment and plan',),
    # ED only (erInitial.json turns).
    'edcourse': ('ed course',),
    'mdm': ('medical decision making',),
    'disposition': ('disposition',),
}
HEADER = re.compile(r'^#{1,3}\s*(.+?)\s*$')


def phrase_re(phrase: str) -> re.Pattern:
    """Compiled pattern for one any-of phrase."""
    tail = r'(?!\d)' if phrase[-1].isdigit() else ''
    return re.compile(r'(?<![A-Za-z0-9])' + re.escape(phrase) + tail, re.I)


def sections(note: str) -> dict[str, str]:
    """Section key -> text under every header of that section."""
    out: dict[str, list[str]] = {}
    current = None
    for line in note.splitlines():
        m = HEADER.match(line)
        if m:
            title = m.group(1).lower()
            current = next((k for k, hs in SECTION_HEADERS.items()
                            if any(title.startswith(h) for h in hs)), None)
            continue
        if current:
            out.setdefault(current, []).append(line)
    return {k: '\n'.join(v) for k, v in out.items()}


def count_in(text: str, phrases: list[str]) -> int:
    """Total matches of every phrase in text."""
    return sum(len(phrase_re(p).findall(text)) for p in phrases)


def section_text(note: str, keys: list[str]) -> str:
    """The note's text under the given section keys, joined."""
    s = sections(note)
    return '\n'.join(s.get(k, '') for k in keys)
