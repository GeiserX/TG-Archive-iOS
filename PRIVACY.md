# Privacy Policy: Archive TG for iOS

Archive TG is a read-only reader for a Telegram-Archive server that you run yourself. The app sends your data only to the server you enter in it, and nothing to the developer. The one other service it uses is Apple Maps, to draw the map of a location. It has no developer server, no accounts of its own, no ads, no analytics and no tracking, and we never sell or share data.

## What the app sends, and where

- **To your server.** The address is the one you type or paste. When you sign in, the app sends it your username and password, or the share link's token. Then it sends the requests that read your chats, messages, media and search results. Everything it shows comes from that server, except Apple's maps.
- **To Apple Maps, for a location whose archived map picture is missing or does not load.** When such a message is on the screen, the app shows a map of the place, and iOS loads that map from Apple. Apple then receives the area of the map. The app adds no name, message or login. If you tap a location, Apple Maps opens at that point.
- **Never to the developer.** The app contains no analytics, crash reporting, advertising or tracking code, and it sends nothing to us. We never see your server's address, your login or your archive.
- **Never to Telegram.** The app does not contact Telegram. Your server made the backup; the app only reads it.

## What stays on your iPhone

- **The session.** After you sign in, the server's session cookie is kept in the iOS Keychain, on this device only and never synced. Your password and share token are never stored.
- **The last server address and username,** so the connect and sign-in screens can fill them in, and a marker that the app has run before. These are kept in the app's settings on this device.
- **A cache of media.** Photos, thumbnails and files you open are kept in the app's cache so they load faster. The app asks your server each time before it shows a cached copy. Chat and sender pictures are the exception. One that you saw since you opened the app shows at once, while the app asks again. It goes if your server refuses it.

When you sign out, the app removes the session, the cache and downloaded files from the iPhone, and asks your server to end the session. If your server doesn't confirm it, the app tells you, and the session may stay active there until it expires. Settings also has Clear Cache. Deleting the app removes everything except the Keychain item, which the app removes the next time it is installed and opened.

## Your server

Your server's owner decides who can sign in, what each login can see, and how long sessions last. What your server records is governed by how its owner set it up, not by this app.

## Contact

Questions and requests: https://github.com/GeiserX/TG-Archive-iOS/issues

Last updated: December 2026.
