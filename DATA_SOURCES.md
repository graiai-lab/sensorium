# Data sources and credits

The files under `results/` hold notes, prompts and edits made from test cases.
No model in this repository was trained on any of them. The cases are
conversations written by a language model from the published reports below, or
real transcripts where stated. Counts are unique case IDs in `results/`
(2026-11-21).

| Source | Cases | Licence | Credit |
|---|---|---|---|
| DisTEMIST corpus | 62 (with CodiEsp) | CC BY 4.0 | Miranda-Escalada A, Farré E, Gasco L, et al. DisTEMIST corpus. Zenodo. doi:10.5281/zenodo.7614764 |
| CodiEsp corpus | (counted above) | CC BY 4.0 | Miranda-Escalada A, Gonzalez-Agirre A, Krallinger M. CodiEsp corpus. Zenodo. doi:10.5281/zenodo.3837305 |
| MTSamples | 54 | Shared for educational purposes with credit, per the site | Sample reports from [www.mtsamples.com](https://www.mtsamples.com) |
| VA physician-patient transcripts | 38 | CC0 | Weiner SJ, Schwartz A. Physician-patient transcripts with 4C coding analysis (Contextualizing Care). data.gov |
| ACI-Bench | 12 | CC BY 4.0 | Yim W et al. ACI-BENCH: a novel ambient clinical intelligence dataset for benchmarking automatic visit note generation. Sci Data 2023 |
| MTExamples | 4 (psychiatric and OB-GYN discharge; source match confirmed for none of the four by text) | Copyright mtexamples.com; for informational and educational purposes | Sample reports from [www.mtexamples.com](https://www.mtexamples.com) |
| Ward cases (`ward_1` to `ward_4`, versions) | 15 | Ours | Written for this project as test cases (4 prior notes and 4 dictations, thalamus commit b39f53de1, 2026-04-21); no published source |

If a rights holder asks, the cases built from their reports will be removed.
