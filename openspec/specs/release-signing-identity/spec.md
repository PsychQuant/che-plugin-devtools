# release-signing-identity Specification

## Purpose

TBD - created by archiving change 'idd-107-108-release-identity-and-plugin-version'. Update Purpose after archive.

## Requirements

### Requirement: The identity is compared the way macOS compares it

`signing-identity.sh` SHALL take the designated requirement of the earlier file and ask `codesign` whether every architecture of the new file satisfies it. It SHALL answer `same` (exit 0), `changed` (exit 3), `no-earlier` (exit 4: no earlier file, or one signed ad-hoc or not at all) or `unknown` (exit 1). A question that could not be answered SHALL be `unknown`, never `same` or `no-earlier`. With `changed` it SHALL print the steps a user has to take. `mcp-deploy` and `cli-deploy` SHALL run it against the last published release before they publish, and SHALL stop on `changed` and on `unknown`.

#### Scenario: A new build is compared with the last release

- **WHEN** a binary is about to be published
- **THEN** the answer decides whether the deployment goes on

##### Example: identities of two builds

| Earlier file | New file | Exit |
| ------------ | -------- | ---- |
| lasting, identifier A | lasting, identifier A | 0 |
| lasting, identifier A | lasting, identifier B | 3 |
| lasting, identifier A | ad-hoc | 3 |
| lasting, identifier A | one architecture A, the other B | 3 |
| ad-hoc | lasting, identifier A | 4 |
| none | lasting, identifier A | 4 |

##### Example: GitHub does not answer

- **GIVEN** the list of releases cannot be read
- **WHEN** the new binary is compared with the last release
- **THEN** the answer is `unknown` with exit 1, not "no release yet"

---
### Requirement: A local install keeps the identity or says it changed

`signing-identity.sh install` SHALL put the new file in place by a rename. It SHALL keep a valid signature as built. Without one it SHALL sign with `DEVELOPER_ID` when that is set and ad-hoc otherwise, under the identifier of the file installed before. After the install it SHALL compare with the file installed before and print the steps when the identity changed. When it cannot sign or copy, it SHALL leave the earlier file as it was. No skill SHALL sign a file in `~/bin` ad-hoc by any other way.

#### Scenario: A build is installed over an earlier one

- **WHEN** a file already stands at the target
- **THEN** the user learns whether its permissions still apply

##### Example: an unsigned build without a certificate

- **GIVEN** a file with a lasting identity at the target, and no `DEVELOPER_ID`
- **WHEN** an unsigned build is installed
- **THEN** it is signed ad-hoc under the same identifier, installed, and the answer is `changed` with the steps

##### Example: signing fails

- **GIVEN** a `DEVELOPER_ID` that is not in the keychain
- **WHEN** an unsigned build is installed
- **THEN** the exit is 1 and the earlier file is unchanged

---
### Requirement: The signing template uses one fixed identifier

The signing script that `mcp-sign-pipeline` writes SHALL pass `--identifier` with one value set at installation, and SHALL refuse to sign while the placeholder is still there.

#### Scenario: The script is run

- **WHEN** a release binary is signed
- **THEN** its identifier does not depend on the file name or on how it was built

##### Example: the placeholder was not replaced

- **GIVEN** the script as it stands in the template
- **WHEN** it is run
- **THEN** it exits 1 and names the identifier as missing
