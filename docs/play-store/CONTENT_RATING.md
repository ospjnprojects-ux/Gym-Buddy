# Content rating questionnaire (IARC)

Play Console > Policy and programs > App content > Content rating > Start questionnaire.

- Email for the rating certificate: **[CONTACT EMAIL]**
- Category: **All other app types** (not a game; not social/communication as main purpose).

| Question (short) | Answer | Reason |
|---|---|---|
| Violence (any kind) | No | |
| Fear / horror | No | |
| Sexuality, nudity | No | |
| Language (profanity, crude humour) | No | Motivation messages are clean (checked bank in `app/assets/reminders/messages.json`) |
| Controlled substances (drugs, alcohol, tobacco) | No | Food diary is about food; no alcohol or drug content promoted |
| Gambling, simulated gambling | No | Rubies/rewards are earned by working out, cannot be bought or cashed out, no chance-based mechanics |
| Does the app let users interact or exchange content with other users? | **No** | Feedback goes only to the user's own server operator; no public posting, no chat between users |
| Does the app share the user's current physical location with other users? | No | Location is used only on the phone (and optionally to the user's own server / chosen travel-time provider) |
| Does the app allow purchases of digital goods? | No | No in-app purchases |
| Does the app contain ads? | No | (Also answer **No** in App content > Ads) |
| Unrestricted internet / web browser | No | It only opens specific links (maps, sources) in the user's browser |

Expected result: **Everyone / PEGI 3 / USK 0** (or equivalent).

## Other "App content" declarations (same page)

- **Ads:** No ads.
- **Target audience and content:** ages **18 and over** recommended (fitness/diet data; avoids
  the Families policy). If the team wants teens: 13+ is possible, but then the Families/teen
  rules must be read first. Do **not** select under 13.
- **News app:** No.
- **COVID-19 contact tracing / status:** No.
- **Government app:** No.
- **Financial features:** None.
- **Health apps declaration:** select the fitness/nutrition tracking features (activity and
  fitness tracking, nutrition and diet tracking). Not a medical device; no clinical claims.
- **Data safety:** see DATA_SAFETY.md.
- **App access:** see REVIEWER_ACCESS.md ("All functionality is available without special access" is NOT quite true for the optional server; use the instructions there).
- **Permissions declarations:** see PERMISSIONS_DECLARATIONS.md (background location).
