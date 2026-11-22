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

## Drug vocabulary (`assets/vocab/drug-vocabulary.tsv`)

2,538 drug names the app uses to check drug words in transcripts. Built from
UMLS 2025AB terms, kept when a token also appears in the ClinCalc Top 300
generic list, RxNorm brand names, or open protocol texts (WVEMS Protocols 2026,
CC BY-SA 4.0; the ProtocolBook, CC BY-SA 4.0; the WHO Pocket Book of Hospital
Care for Children 2013, read locally, its text not included). 279 of the terms come only from
UMLS sources with extra restrictions; the UMLS licence allows its content as an
integral part of an application.

This product uses the UMLS Metathesaurus, 2025AB release, from the U.S.
National Library of Medicine. Drug selection used the ClinCalc DrugStats Top
300 (Kane SP, ClinCalc DrugStats Database, clincalc.com), from MEPS data of
the Agency for Healthcare Research and Quality.

If a rights holder asks, the cases built from their reports will be removed.
