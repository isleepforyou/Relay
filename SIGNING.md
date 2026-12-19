# Relay release signing

The app uses the P-256 public key in `mac/update-public.der.b64`. GitHub Actions signs the final ZIP files and Windows executable with the matching private key, stored as the encrypted Actions secret `RELAY_RELEASE_P256` (Base64 PKCS#8 DER). Each companion .sig file is a DER ECDSA signature over the asset using SHA-256. Keep release tags restricted to trusted maintainers. Never change the pinned key without arranging a trusted transition for installed clients.

GitHub Actions checks the macOS signature before publication and runs an isolated installation and rollback test. After publication it downloads the public update and verifies it again. The signature protects upgrades from a previously trusted installation. It does not establish an OS publisher identity on first installation.

## Apple Developer ID and notarization

These optional steps require a paid Apple Developer Program account with a Developer ID Application certificate and its private key. Configure the following in GitHub Settings → Secrets and variables → Actions. Never put these values in source control or chat.

- `APPLE_CERT_BASE64` holds a Base64 export of the password-protected Developer ID Application .p12.
- `APPLE_CERT_PASSWORD` unlocks the export.
- `APPLE_TEAM_ID`, `APPLE_ID` and `APPLE_APP_PASSWORD` are the team ID, Apple account email and app-specific password for notarytool.

After adding all five secrets, set the **variable** `SIGN_APPLE` to `true`. The next release uses a temporary keychain, signs with hardened runtime and microphone entitlement, waits for notarization, staples the ticket and checks Gatekeeper acceptance. Signing failures stop publication. With this option off, the app has an ad hoc signature. See [Apple Developer ID](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/).

## Windows Authenticode

Set up a Microsoft Artifact Signing public trust profile and grant the Azure identity only the signing role for that profile. Configure GitHub Actions OIDC for trusted release tags in this repository only. Add these Actions variables from the Azure configuration.

- `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`
- `SIGNING_ENDPOINT`, `SIGNING_ACCOUNT`, `SIGNING_PROFILE`

Then set `SIGN_WINDOWS` to `true`. Actions signs and timestamps Relay.exe and verifies the certificate before rebuilding the Windows ZIP. A failed check stops publication. When disabled the EXE has a detached Relay signature only. A trusted publisher certificate cannot guarantee immediate SmartScreen reputation. See [Microsoft's action](https://github.com/Azure/artifact-signing-action) and [SmartScreen guidance](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/smartscreen-reputation).
