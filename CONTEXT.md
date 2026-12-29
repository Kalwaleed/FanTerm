# FanTerm — terms

| Term | Meaning |
|---|---|
| Automatic | macOS controls the fan. SMC mode 0. On an M4: mode 0 (the fan turns) or mode 3 (it stands still), and `Ftst` 0 |
| Manual | FanTerm sets the fan target. SMC mode 1 |
| Request | The speed you select. On Mac17,10 the last Automatic target and thermal boost can raise the applied target above it |
| Target | The speed that the SMC commands (`FnTg`) |
| Limits | The minimum and maximum speed of one fan, read from the SMC |
| Helper | The root program that writes to the SMC |
| Last speed | The saved speed that the app sends again at start |
| Overheat | Adaptive cooling returns to Automatic at 105 °C or Heavy pressure. Full blast continues at Heavy and ends above it. Beta Macs use 95 °C or Moderate pressure |
| Proof | The step 1 hardware test (`scripts/step1.sh`) |
