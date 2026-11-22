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

## Test audio (`assets/test_audio/`)

Six clips cut from public benchmark recordings, used by tests and the in-app
test screens. All are simulated or enacted encounters.

| Clips | Source | Licence | Credit |
|---|---|---|---|
| `figshare_osce_30s.wav`, `figshare_osce_60s.wav`, `osce_quiet_collapse_res0023_130s.wav`, `osce_quiet_collapse_res0189_100s.wav` | OSCE respiratory interviews | CC0 1.0 (figshare article 16550013) | Fareez F, Parikh T, Wavell C, et al. Sci Data. 2022;9:313. doi:10.1038/s41597-022-01423-1 |
| `primock57_30s.wav` | PriMock57 | CC BY 4.0 | Papadopoulos Korfiatis A, Moramarco F, Sarac R, Savkov A. ACL 2022. doi:10.18653/v1/2022.acl-short.65 |
| `nazmulkazi_30s.wav` | Kazi et al. psychiatric dataset | CC BY 4.0 | Kazi N, Kuntz M, Kanewala U, Kahanda I. Zenodo. 2020. doi:10.5281/zenodo.4279041 |

`test/fixtures/sim_vad/osce_gaps_*` are speech probabilities and segments from
three of the OSCE clips joined by silences (`tool/make_vad_gap_clip.py`).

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
