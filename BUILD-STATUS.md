# Verification status

Prepared on 27 November 2026.

| Check | Result |
| --- | --- |
| Existing Frame browser password derivation vs independent Node.js reference | Passed: Unicode UTF-8 password, 600,000 PBKDF2-SHA256 iterations, 16-byte salt, 32-byte output |
| Info.plist XML and required display metadata | Parsed successfully |
| Existing Worker protocol review | Confirmed `/api/session`, `/api/auth/parameters`, `/api/login`, account header, catalogue and playback-ticket routes |
| Existing relay protocol review | Confirmed `/healthz`, signed stream/subtitle routes and rewritten HLS resources |
| Swift core tests | Written; not run |
| iPhone compilation | Not run: awaiting target GitHub repository |
| Simulator compilation and launch | Not run: awaiting target GitHub repository |
| Device signing and installation | Not run |
| Cloudflare/Frame live sign-in | Not run |
| Native playback and full offline movie download | Not run |

This is source code and a prepared xtool GitHub Actions workflow, not a verified app release. Do not interpret static checks or protocol matching as evidence that the Swift app has compiled or that end-to-end playback has passed.
