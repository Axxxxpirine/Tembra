# Security policy

Tembra handles recordings of conversations. Its design keeps them on the user’s devices:

- no account and no server of the publisher; sessions live in the app’s private storage and, if iCloud is on, in the user’s own iCloud Drive container
- files at rest use iOS data protection (`completeUnlessOpen`); the session being captured stays readable until it is sealed so that recording survives a screen lock
- the optional Face ID / Touch ID lock keeps its setting in the keychain and hides the app preview in the app switcher
- transcription and speaker separation run on the device; the only download is the speaker separation model, which carries no session data
- the advertising SDK on iPhone never receives session content, and no ad is shown during a recording
- on Mac, the ChatGPT summary runs the Codex engine of the installed ChatGPT app only if it is signed by OpenAI (team `2DC432GLL2`), in a separate space, with no tools, and after the user confirms each request; the audio is never sent

## Reporting a vulnerability

Report vulnerabilities privately through GitHub (**Security → Report a vulnerability** on this repository) or by email to [info@xprn.dev](mailto:info@xprn.dev). Please do not post exploitable details or real recordings in a public issue.

Include the affected version, your iOS or macOS version, the steps to reproduce and the impact.

## Supported versions

Only the latest release of each app is supported.
