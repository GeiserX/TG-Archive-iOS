# Privacy Policy: Archive TG for iOS

Archive TG is a read-only reader for an Archive-TG server that you run yourself. The app asks only the server you enter for your archive, and sends nothing to the developer. The one other service it contacts by itself is Apple Maps, to draw the map of a location. It has no developer server, no accounts of its own, no ads, no analytics and no tracking, and we never sell or share data.

## What the app sends, and where

- **To your server.** The address is the one you type or paste. When you sign in, the app sends it your username and password, or the share link's token. Then it sends the requests that read your chats, messages, media and search results. Everything it shows comes from that server, except Apple's maps.
- **To Apple Maps, for a location without an archived map picture to show.** The picture can be missing, fail to load, or be off limits because your login may not download files. When such a message is on the screen, in the demo too, the app shows a map of the place, and iOS loads that map from Apple. Apple then receives the area of the map. The app adds no name, message or login. When there is an archived picture, but Low Data Mode holds it back or your server asked the app to wait, the app draws a plain pin and asks Apple for nothing.
- **Outside the app, when you tap.** A location opens in Apple Maps with its exact point and, for a venue, its name. A link opens in your browser, your mail app or the app it belongs to. A file you share goes where you send it.
- **Never to the developer.** The app contains no analytics, crash reporting, advertising or tracking code, and it sends nothing to us. We never see your server's address, your login or your archive.
- **Never to Telegram.** The app does not contact Telegram. Your server made the backup; the app only reads it.

## What stays on your iPhone

- **The session.** After you sign in, the server's session cookie is kept in the iOS Keychain, on this device only and never synced. Your password and share token are never stored.
- **The last server address and username,** so the connect and sign-in screens can fill them in, a marker that the app has run before, and a random number for the current login. By that number the app knows an older login that it could not delete, and does not open your archive with it. It can still send that login to its server, to ask it to end the session. The number goes when you sign out. These are kept in the app's settings on this device.
- **A cache of media.** Photos, thumbnails and files you open are kept in the app's cache so they load faster. The app asks your server each time before it shows a cached copy. A picture that you saw since you opened the app can show at once, or stay on the screen, while the app asks again or your server does not answer. If your server refuses the picture, it goes. If your server refuses only the full-size original, the picture that is already on the screen stays.

When you sign out, the app removes the session, the cache and downloaded files from the iPhone, and asks your server to end the session. If iOS does not let the app delete the session from the Keychain, the app does not open your archive with it again and tries to delete it at the next start. The request to your server can fail too. If your server doesn't confirm it, the session may stay active there until it expires. That server's sign-in page says so until you close the app, sign in there again, or sign out of any server. The server address and username stay, and so do copies that you saved or shared outside the app. Settings also has Clear Cache.

Deleting the app removes everything except those copies and the Keychain item. The next time the app is installed and opened, it asks your server to end that session and removes the item. If iOS does not let it, it tries again at the next start.

## Your server

Your server's owner decides who can sign in, what each login can see, and how long sessions last. What your server records is governed by how its owner set it up, not by this app.

## Contact

Questions and requests: https://github.com/GeiserX/Archive-TG-iOS/issues

Last updated: December 2026.
