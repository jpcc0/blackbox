# Build and verify a release

Run these commands in a clean checkout on Apple Silicon. The app uses the installed Swift compiler and Apple SDK. Go, media tools, an Apple account and a signing team are unnecessary for a local build.

```sh
./scripts/test
./scripts/package
(cd dist && shasum -a 256 -c Blackbox-1.0.0.zip.sha256)
verification=$(mktemp -d .build/check.XXXXXX)
ditto -x -k dist/Blackbox-1.0.0.zip "$verification"
codesign --verify --strict --verbose=2 "$verification/Blackbox.app"
lipo -verify_arch arm64 "$verification/Blackbox.app/Contents/MacOS/Blackbox"
open -n "$verification/Blackbox.app"
```

Try the sample session, scrub to +42 seconds, import the bundled USB events, and check an export. Quit the extracted app before rebuilding. Keep a record of the Git commit, SDK, compiler, architecture and exact ZIP checksum. Update the version in these examples when releasing a different build.

## Signing and GitHub Actions

By default the app is signed ad hoc on the build Mac. This signature checks bundle integrity. It supplies no verified publisher identity or Apple notarization. Gatekeeper can block a downloaded ad-hoc build. Build locally from reviewed source or use a trusted Developer ID distribution. Keep macOS protections enabled.

[Build and test](../.github/workflows/ci.yml) checks the Mac app on pushes to main and pull requests. A separate Linux job exercises the optional Go collector. To produce a downloadable test build, open **Actions → Package Blackbox → Run workflow**, choose the intended ref and run it. Download the result under **Artifacts** on that run. Extract the artifact wrapper before verifying the enclosed ZIP against its adjacent checksum. The [manual workflow](../.github/workflows/package.yml) targets an [Apple Silicon runner](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) and requests read access to repository contents. It uses no signing secrets, does no notarization and publishes no GitHub Release. Artifacts expire after 14 days or earlier if removed.

## Developer ID distribution

Use this procedure only on a trusted release Mac with a valid **Developer ID Application** identity and its private key in Keychain, current Xcode tools and authorization to submit to Apple. The team and credentials remain local. Review [Apple's signing requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) before release.

```sh
security find-identity -v -p codesigning
# Replace the placeholder with the exact Developer ID Application identity.
SIGN_IDENTITY='Developer ID Application: Your Organization (TEAMID)' ./scripts/package
codesign --verify --strict --verbose=2 .build/Blackbox.app
codesign -dvvv .build/Blackbox.app
```

Check the displayed authority, team, secure timestamp and hardened runtime flag. Create a Keychain profile interactively if needed. The next command submits the signed ZIP to Apple's notary service. See [Apple's custom workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) for credential options and how to retrieve the submission log.

```sh
xcrun notarytool store-credentials blackbox-notary
xcrun notarytool submit dist/Blackbox-1.0.0.zip --keychain-profile blackbox-notary --wait
```

Proceed only when Apple reports **Accepted**. Staple to the app, then create a new ZIP containing that ticket. Running the build again would replace the stapled app.

```sh
xcrun stapler staple .build/Blackbox.app
xcrun stapler validate .build/Blackbox.app
codesign --verify --strict --verbose=2 .build/Blackbox.app
spctl --assess --type execute --verbose=4 .build/Blackbox.app
ditto -c -k --keepParent .build/Blackbox.app dist/Blackbox-1.0.0-notarized.zip
(cd dist && shasum -a 256 Blackbox-1.0.0-notarized.zip > Blackbox-1.0.0-notarized.zip.sha256)
```

Check the new archive on a clean Mac before distribution. Keep signing material, credentials, notary logs and private session data out of source control. The Developer ID and notarization steps are operator instructions. They were not performed for the local ad-hoc build.
