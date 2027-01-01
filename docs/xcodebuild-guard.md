# Signed Xcode builds: locked screen and empty account list

The `xcodebuild` wrapper in `~/.local/bin` stops a command with `-allowProvisioningUpdates`, before Xcode starts, if the macOS screen is locked or if Xcode's cached account list is empty. It only reads the lock state and that list. The login window, where nobody is logged in, counts as a locked screen.

## Cause

Xcode keeps the login in the keychain, and a list of account identifiers in `~/Library/Preferences/com.apple.dt.Xcode.plist`, under `DVTDeveloperAccountManagerAppleIDLists["IDE.Identifiers.Prod"]`.

While the screen is locked, the keychain refuses to hand out the login with error `-25308` (`errSecInteractionNotAllowed`). Xcode 27 takes that for a broken login and overwrites the list with `[]`. From then on every signed build fails with `No Accounts`, also after the screen is unlocked.

The login itself is still in the keychain, and the Xcode app can still show the account as signed in. So do not ask the owner to sign in again. Only the list needs repair.

## Repair

1. Wait until the screen is unlocked. On a locked screen, the next signed build can empty the list again.
2. Take the account identifier, a UUID, from the operator notes on that Mac. Keep it out of repositories, logs and chats.
3. Write the list back:

   ```bash
   defaults write com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists \
     -dict-add "IDE.Identifiers.Prod" '( { identifier = "<account identifier>"; } )'
   ```

4. Check that the list is no longer empty. This prints only the number of accounts:

   ```bash
   defaults export com.apple.dt.Xcode - | /usr/bin/python3 -c 'import plistlib, sys; print(len(plistlib.loads(sys.stdin.buffer.read())["DVTDeveloperAccountManagerAppleIDLists"]["IDE.Identifiers.Prod"]))'
   ```

5. Run the signed build again while the screen is unlocked.

If there are no notes, ask the owner to open Xcode > Settings > Accounts while the screen is unlocked, and repeat step 4. Only if the account is missing there, or a signed build still fails with a filled list and an unlocked screen, does the owner have to sign in again.
