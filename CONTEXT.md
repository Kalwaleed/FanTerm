# FanTerm — terms

| Term | Meaning |
|---|---|
| Automatic | macOS controls the fan. SMC mode 0. On an M4: mode 0 (the fan turns) or mode 3 (it stands still), and `Ftst` 0 |
| Manual | FanTerm holds the fan at one speed. SMC mode 1 |
| Target | The speed that the SMC commands (`FnTg`) |
| Limits | The minimum and maximum speed of one fan, read from the SMC |
| Helper | The root program that writes to the SMC |
| Last speed | The saved speed that the app sends again at start |
| Overheat | A core at 105 C or more, or a macOS heat warning. The helper returns the fans to Automatic |
| Proof | The step 1 hardware test (`scripts/step1.sh`) |
