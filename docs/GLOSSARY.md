<!--
SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
SPDX-License-Identifier: MIT
-->
# Glossary

One word per thing in the app's English texts, so that people find again what a message named, and translators get one
term to translate. New strings use the term in the first column. Rules for strings in general:
[LOCALIZATION.md](LOCALIZATION.md).

## Accounts

| Term | Means | Not |
|---|---|---|
| **log in**, **log out** | Using the app with an account; ending that. Logging out revokes the app password and removes the account and its data from the device, nothing on the server. The confirmation asks "Log out of *name*?". | sign in, sign out, remove account |
| **Logged out** | The state in which the server no longer accepts the account's login. The app still shows what is saved; the button is "Log in again". | Signed out |
| **account** | A user on a server, as the app lists it | profile, login |

"Login" is the noun ("Your login is no longer valid"), "log in" the verb.

## Places

| Term | Means | Not |
|---|---|---|
| **Library** | The photos and videos of the timeline folders and of the folders added in Settings, as one of two views | Timeline (except "Timeline folders", the setting) |
| **My Photos** | The view of the Library with the user's own photos: everything on their own storage, or the folders they chose | Personal photos, own photos |
| **All Photos** | The view of the Library with the user's own photos and the shared folders they want in it | the zoom level, which is **All** |
| **Recently deleted** | The place deleted photos go to and are restored from. Messages about deleting name it: "Moved 3 items to Recently deleted". | trash, trash bin |
| **trash bin** | Only the feature of the server, where the text is about the server: "The trash bin is disabled on your server". | |
| **Recently Deleted** (both words capitalized) | The album of the system's Photos app, in the texts of Free up space | |
| **Archive** | Photos hidden from the Library | hidden photos |
| **Smart album** | An album that fills itself from rules or a saved search | saved search, filter |

## Shared photos

Four things look alike and are not the same:

| Term | Means | Where |
|---|---|---|
| **Shared albums** | Albums with several people: ones others shared with the user | the place **Shared** |
| **Shared with you** | Files and folders others shared with the user, outside albums | in **Shared** |
| **Partner sharing**, **partner photos** | A folder someone shares with the user whose photos appear in All Photos, with a badge. The section **Partner sharing** in Settings shares the user's own folder | Settings › Sharing & family (Mac: Sharing) |
| **Family library**, **family folder** | One shared folder the whole family adds photos to; the app suggests which. The library is the feature, the folder the place on the server. | Settings › Sharing & family (Mac: Sharing) |

**Shared** alone is the name of the place in the sidebar and in Collections.

## Capitals

- iPhone, iPad and Vision Pro: sentence case for titles, buttons and rows ("Smart albums", "New smart album",
  "Family library").
- Mac: menus, the commands of the command palette and buttons that repeat a menu command are in title case
  ("New Album…"), as Mac apps do; screen titles stay in sentence case. A text that differs has two keys
  (`PlatformWording.title(mac:other:)`).
- Apple TV: title case, as tvOS does ("Shared Albums", "Log Out").
- Names of features the system owns keep the system's spelling: Live Photo, Photo Shuffle, Lock Screen, Face ID.

Some older buttons are still in title case on the iPhone ("Edit Rules", "Rotate Right"); change them when their screen is
worked on.
