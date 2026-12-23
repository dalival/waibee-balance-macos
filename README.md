# Waibee Balance

Waibee Balance shows the personal balance for your active Waibee group in the macOS menu bar.
It requires macOS 13 or later and uses AppKit, WebKit, Foundation and Security.

## Install

With the Command Line Tools for Xcode installed, run these commands from the `macOS` directory.

~~~sh
./build.sh --install
open "$HOME/Applications/Waibee Balance.app"
~~~

Run `./build.sh` to build a local copy in `build/Waibee Balance.app`.
Run `./build.sh --dmg` to build a disk image for Apple silicon and Intel Macs.
Open the image and drag Waibee Balance into Applications.
The app and the disk image use the [official Waibee icon](https://waibee.com/favicon/favicon.svg).

## Sign in

Choose **Sign In...** and select Microsoft on the Waibee page. The sign-in window also opens on first launch.
The built-in browser keeps its own sign-in data between launches, separate from Chrome.
Each sign-in starts a fresh Waibee session. Microsoft may remember your account and may require MFA again.

Waibee Balance checks the personal balance before saving the Waibee session in Keychain.
Closing the window cancels sign-in. When the session expires, choose **Sign In...** again.

## Fetch a balance

Click the balance and open **Autofetch**. The default is **5 min**.
Choose **1 min**, **5 min**, **15 min**, **30 min**, **1 hour** or **Off**.
The app also fetches at startup and when you choose **Fetch**.
For temporary network failures and HTTP 5xx responses, the app retries once after five seconds.
For HTTP 429 or 503, a longer Retry-After pauses requests, including manual refresh and sign-in.
If Waibee rotates session cookies before a balance request fails, the app saves them in Keychain.
When Waibee returns HTTP 401, the app removes the expired session.
At the one-minute interval, an exclamation mark flags the last known balance after five consecutive failed refreshes.
At other intervals, it appears after one failed refresh. A retry counts as part of the same refresh.
The menu shows the error and the last successful update in local time.
For example, it shows `Updated at 11:34` today or `Updated at Nov 28, 19:22` for an earlier date.

While the menu is open, press ⌘R to fetch the balance or ⌘Q to quit Waibee Balance.

The app sends two requests to `https://app.waibee.com/api/v1/`.

1. `GET users/me` reads the user and active group IDs.
2. `GET billing/balances/user/{id}/group/{active_group_id}` reads the personal balance amount and currency.

These are the web dashboard endpoints.
The CLI key authenticates with Waibee Router but returned HTTP 401 from `users/me` during testing. [Waibee Router reference](https://docs.waibee.com/router/api/)

## Uninstall

Choose **Uninstall app** and confirm.
The app removes its Keychain entry, built-in browser data, settings and caches, then moves itself to the Bin.
The source repository can be removed separately.
