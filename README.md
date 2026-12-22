# Document

Documents, spreadsheets and presentations in one Flutter app for iOS and Android.

## Run

Needs Flutter 3.47 or newer (built for 3.50), Xcode for iOS, and Java 17 for Android.

```
flutter pub get
flutter analyze
flutter test
flutter run
```

The Gradle wrapper files `gradlew` and `gradle-wrapper.jar` are not in the project.
Flutter adds them on the first Android build. If it does not, run
`flutter create --platforms=android,ios --org com.gc100 .`, which adds missing files
and keeps the existing ones.

## Spreadsheets in documents and slides

Insert > From spreadsheet puts cells or a chart in a document or on a slide. The table or
chart remembers its source (`SheetLink` in `lib/core/models.dart`) and is only refreshed
when someone chooses Update. The picker and reader are in `lib/ui/from_sheet.dart`.

## Accounts

People sign up and sign in on the device itself; nothing is sent anywhere. `accounts.json` holds
the profiles with salted Argon2id hashes of the password and the recovery code. The first account
uses the `workspace` folder that was there before; others get `accounts/<id>`. Files are kept apart
per account but are not encrypted by the app. See `lib/core/accounts.dart` and `lib/ui/account.dart`.

## Version history

Every save goes through `WorkspaceStore.save`, which records who changed the file and when.
Changes by one person less than 2 minutes apart are one version, up to 10 minutes long.
Old versions are kept as `history/<version>.gz` in the file's folder and are never removed.
`lib/core/version_diff.dart` compares two versions; the screens are in `lib/ui/history.dart`.

Word, Excel and PowerPoint files exported from the app carry the file's history in an extra
part (`docapp/history.bin`, with `docapp/check.txt` to notice changes made in other apps). Importing
one joins the copy that is already here, so everyone's edits are in one history; a file that was
changed in Office since is imported as a new file. PDF, CSV, Markdown and text carry no history.

Files are never synced, so two people's copies of a file only meet through a shared file or a backup.
Both then work like commits: a copy that was made from the one here
replaces it (a fast-forward), an older copy changes nothing, and when both were changed the copy
here stays current and the other is kept in its history as a version marked "Not applied". Any
version can be restored, or saved as a separate file with `copyVersion`.

## Design

The theme, colours, spacing and shared widgets are in `lib/ui/kit.dart` (`Brand.theme`,
`AppBackground`, `Panel`, `PageTitle`). The app uses Inter, bundled in `assets/fonts` under the
SIL Open Font License; files keep their own fonts.

## Before release

- **App ID:** `com.gc100.document` is a placeholder. Change it in `android/app/build.gradle.kts`,
  the Kotlin package folder, and in Xcode under Signing & Capabilities.
- **iOS:** open `ios/Runner.xcworkspace` and choose your team.
- **Android:** copy `android/key.properties.example` to `android/key.properties` and fill it in.
  Without it, release builds are signed with the debug key and Play will not accept them.

Build with `flutter build ipa` and `flutter build appbundle`.

## Code

| Folder | Contents |
| --- | --- |
| `lib/core` | File models, formula engine, Office/PDF/CSV/Markdown formats, storage |
| `lib/editors` | Document, spreadsheet and presentation editors, slide show |
| `lib/ui` | Home screens, design system, shared renderer, sharing and import |
| `test` | Tests for formulas, file formats, templates, storage |
