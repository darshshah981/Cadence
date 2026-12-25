# Cadence verification record

## Scope

The local pass began on 25 December 2026 with main at `bb54558e`, descended from `7275897f`. All runs used a separate clone and disposable development artifacts. The machine ran macOS 26.6.2 (25G83) on Apple silicon with Xcode 27.3 (27C47) and XcodeGen 2.45.3. Compilation for Intel is separate from running on Intel. An observation below describes the named revision or working change only. The [checklist](research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md) retains the exact question for each number. The [ledger](cadence-product-ledger.md#review-42) records repairs.

The installed Developer ID release was 1.0 (1), source `aed7e29a`. It remained in place. The development builds and fixture results below make no claim about that release. No message, recording, credential, external model request, public release or user document is a test fixture. Raw test logs and screenshots stay local. An earlier failure is retained even after a successful replay.

## Delivery and focus

<a name="item-068"></a>
**068 · Passed.** All 7 cases in `ScribeNotchKeyboardInteractionTests` ran on the hosted arm64 Debug app with the change in `d587b594`. Initially the test process was inactive and its nonactivating panel could not receive keys. A secondary normal window alone did not fix it. Requesting frontmost status for the test process itself and requiring an active key window before transferring focus did. The explicit run completed in 0.602 seconds with no exclusion or external focus helper. This verifies keyboard handling in the harness. VoiceOver and other applications have separate checks.

<a name="item-075"></a>
**075 · Passed.** The earlier [13 of 18 result](../tools/ComposeHeadless/README.md) remains in the record. On `ce3e7a83`, `tools/ComposeTestHost/integration-cli-run.sh --run` ran all 18 cases in the trusted process with its separate synthetic peer bundle. The independent host read back native, multiline, Unicode, web textarea and contenteditable values. It checked ownership, selection, one copy, refusal of a repeated write, noneditable buttons, a secure field, changed field, different process and bundle, recreated window, cleared capture, partial event and terminated process. There were 18 passes, zero failures and no operator intervention. The two controlled bundle identities do not certify a third-party application.

A separate run in physical TextEdit stopped partway through insertion. A subsequent readback and selection replacement passed, as did an offline **Words** run with local Base English, no provider call, no automatic post and the same-named sibling unchanged. Keep the original interruption visible when assessing real editors.

## Speech and vocabulary

<a name="item-083"></a>
**083 · Passed for the paired comparison.** The [pause probe](../tools/DictationPauseProbe/README.md) ran `tail`, `repeat-tail`, `detect-tail` and `detect-repeat-tail`, 10 alternating pairs apiece with synthetic speech and cached Base English. In each pair a Thursday request was corrected to Friday. Two arms repeated part of the ending. All 40 split outputs matched their full decoder output byte for byte. First and last words and expected words matched in both paths. The 20 detected-boundary comparisons observed zero changed or unavailable preview prefixes. This does not justify enabling the experimental path by default. The six sets of 100 pause-reuse pairs had zero text mismatches. Silent endings reused 300 of 300 previews, late corrections 0 of 300. Other work ran concurrently, so those timings cannot certify a performance target.

<a name="item-101"></a>
**101 · Comparison completed, decoder hints rejected.** The six calls below use two synthetic recordings, reversed arm order, a fixed postprocessor and a conflicting field hint on the second clip. Times are individual decoder observations in milliseconds. The field authorized only the six bytes of the hint. No unrelated canary entered either output. An empty result is a failure to produce speech, even though it contains no unrelated terms.

| Input | Source bytes read / hint bytes / prompt bytes | First clip ms | Second clip ms | Raw exact | After correction | Unrelated words | Empty |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| No prompt | 0 / 0 / 0 | 161.0 | 107.8 | 1/2 | 1/2 | 0 | 0/2 |
| Dictionary | 0 / 0 / 15 | 40.9 | 42.4 | 0/2 | 0/2 | 0 | 2/2 |
| Dictionary plus field | 34 / 6 / 23 | 42.0 | 40.1 | 0/2 | 0/2 | 0 | 2/2 |

The ordinary decoder preserved Friday but missed the first name and compound technical spelling. The postprocessor repaired the technical spelling. The second clip preserved both the name and Thursday. A separate explicit app-scoped alias made both sentences exact and left the unrelated app unchanged. It was chosen after seeing the error. Do not promote either decoder prompt. A future comparison must include names that look similar in the same app and count empty output explicitly.

## Packaging and source provenance

<a name="item-010"></a>
**010 · Passed in a disposable packaging rehearsal.** Six tests, 22 independent temporary repositories, 66.226 seconds. Run `python3 -m unittest -v scripts.tests.test_package_release` on macOS. Each repository had its own HOME, dummy application, fake identity and previous image. Git, the actual packaging and bundle identity scripts, property-list reads, checksum and file operations ran locally. Signing, image creation, Apple submission, ticket and Gatekeeper clients were stand-ins. No profile, production credential, release artifact or Apple service was used.

- Submission exit, Invalid, In Progress, incomplete ID, invalid ID and malformed receipt all halted before stapling. Failure at stapling, ticket validation or Gatekeeper left only a pending image. Skipping submission never created the release filename.
- A dirty start, a mismatched bundle, a changed tracked file, an added file, a changed commit and a late source edit each halted promotion. A new file, directory and dangling symlink survived the destination race. Changing the checked bytes or substituting a symlink also prevented promotion.
- The successful control alone produced the checked, stapled bytes as `Cadence.dmg`. Each rehearsal left the prior image recoverable and removed the temporary OAuth configuration. This establishes the local control flow. A real archive, actual acceptance and independent mounted-image verification are separate gates.

<a name="item-039"></a>
**039 · Passed.** At `9fa81935`, XcodeGen 2.45.3 regenerated a clean checkout without a tracked diff. Parsing the generated project by target and its own Sources build phase gave exact equality to the corresponding on-disk Swift file sets. There were 187 app, 94 unit test and one UI test source files, with no duplicate filenames within each set. The target names were `Cadence`, `CadenceTests` and `CadenceUITests`.
