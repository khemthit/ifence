<img src="Icon/AppIcon.png" width="128" alt="iFence app icon">

# iFence

`.gitignore` for iCloud Drive. Folders that your tools can make again, such as `node_modules` or `.venv`, stay on this Mac and no longer fill iCloud. Your own files keep syncing. You choose a folder and see what would leave iCloud before anything happens. From then on an app in the menu bar keeps new ones out by itself. The command line tool `ifence` does the same for scripts.

## Know this first

The app says "keep out of iCloud". The command line tool and this page also say "fence", which means the same.

- **What you keep out leaves iCloud.** It stays on this Mac. It disappears from iCloud.com, from your other devices, and for people you share the folder with.
- **It has no copy in iCloud any more.** Keep out only what you can make again, such as installed packages, or what has another backup.
- **This does not protect secrets.** A file may upload before it is fenced.
- **Every Mac does this for itself.** Another Mac loses its copy, and what you install there syncs again until iFence runs there too.
- **Apple does not document the mechanism**, an attribute named `com.apple.fileprovider.ignore#P`. On macOS 27.3 it works with iCloud Drive: macOS itself then says that an item is left out of sync. An update of macOS can change that.

## The app

Download `iFence.dmg` from the [newest release](https://github.com/khemthit/ifence/releases/latest) and open it. In the window that opens, drag iFence to Applications. Then open it there. The app is built for macOS 13 or later, for Macs with Apple silicon and with Intel. With iCloud Drive it has only been used on macOS 27.3. On macOS 15, 26 and 27.0, a script has tried the main steps, on Macs without iCloud, and with Intel only on macOS 15.

**macOS blocks it at first,** because Apple has not checked it. Click Done (Cancel before macOS 15), not Move to Trash. Then open System Settings > Privacy & Security, scroll down to Security and click Open Anyway. The button stays there for about an hour. macOS warns once more. This time choose to open it, and enter an administrator's password if it asks. All of this comes again with every update.

**To build it yourself,** you need the Command Line Tools (`xcode-select --install`), not Xcode. macOS does not block what was built on the same Mac.

```
./build-dmg.sh
open build/iFence.dmg
```

If the first command fails on an older macOS, run `./build-app.sh` instead and drag `build/iFence.app` to Applications.

**The first time,** press Choose Folder… and pick the folder with your projects, or all of iCloud Drive. The window lists what does not need iCloud, with its size. Take a tick away to leave something in iCloud. If macOS asks whether iFence may use iCloud Drive, allow it. iFence still changes nothing before you press the button at the bottom, and Cancel changes nothing at all. To be careful, go through "Check it on your iCloud Drive" with a test folder first.

On the page after that, press **Open at Login**. Without it, new items go to iCloud after a restart until you open the app.

**From then on,** iFence works in the menu bar and has no icon in the Dock. The icon there is a cloud above a wall, and it tells how things are:

| Icon | Meaning |
|---|---|
| Cloud without a sign | All is well. New items stay out |
| Pause sign in the cloud, faded wall | Paused. New items go to iCloud |
| Exclamation mark in the cloud, one brick missing | iFence needs you. Click it to see why |

**To change something,** click the icon and choose Open iFence. A tick means: only on this Mac. Each click on a tick asks before anything happens.

- To put something back in iCloud, take its tick away.
- To keep something else out, choose Keep Something Else Out… and pick the folder or file.
- To keep out everything with a certain name, also when there is none yet, choose Type a Name… and enter one, such as `build` or `*.log`. More about that is in "Rules" below.
- To stop looking after a folder, choose Remove from iFence… in the menu with the three dots. You decide whether what is out of iCloud goes back there.

The window has a column on the left as soon as there is more than one folder.

**From Finder,** you can right-click a folder and choose Quick Actions > Keep Out of iCloud…. The app then asks whether all of it should leave iCloud, with your own files in it. If tools have made something in there, the question has a second answer: only what tools have made stays out, usually in all of the folder around it, such as iCloud Drive. Your own files keep syncing.

Turn this entry on once: open the app, right-click any folder in Finder, choose Quick Actions > Customize and tick "Keep Out of iCloud". The button Open Finder Extensions in the app's Settings opens the same list. If you see something else, go to General > Login Items & Extensions in System Settings and click the info button beside Finder (before macOS 15: Privacy & Security > Extensions > Finder).

To add the folder with your projects, drag it onto the window instead, or choose Add Folder…. If iFence looks after the folder around it already, it asks about that one. If you drag a file, or a folder such as `node_modules`, the app opens the page of the folder around it and ticks it there. What you drop on the icon of the app counts as Keep Out of iCloud.

**To update,** download the newest release. iFence never looks for one by itself. Get Info in Finder shows which version you have. Eject the old disk image if it is still open. Then click the icon in the menu bar and choose Quit iFence, because macOS does not replace an app that is running. Drag the new version to Applications in the same way and choose Replace. Then open it again.

## The command line tool

In the app, open Settings and turn on Command line tool. This puts a link to `ifence` into `~/.local/bin`. If you then turn on Configure shell completions as well, the Tab key completes its commands and your folders in zsh, the shell of macOS. If your shell does not seem to be ready for one of the two, the window shows a command to paste into Terminal. It never changes the settings of your shell itself. If Tab still completes nothing, zsh may be reading an old list. Enter `rm "$_comp_dumpfile"` in Terminal and open a new window: zsh writes that file again by itself.

Without the app, this builds and installs the same, without sudo:

```
./install.sh
```

| Command | What it does | Asks first |
|---|---|---|
| `ifence init` | Writes a `.icloudignore` with rules for Node, Python and Terraform. Never replaces one | no |
| `ifence check` | Shows what the rules match, the sizes, and what is skipped and why. Changes nothing | no |
| `ifence apply` | Approves the rules and fences what they match | yes |
| `ifence watch` | The same, then goes on with new items until you press Control-C | yes |
| `ifence undo` | Lets everything in the folder sync again and withdraws the approval | yes |

Each command takes a folder, or uses the current one. `--yes` answers the question for you.

The exit status is 0 when everything worked, 1 when something did not or you said no, and 2 when the command was written wrongly. Folders without permission, rules that cannot be read and items that you may not change count as failures, because something that matches may still sync. Everything else that is skipped does not, such as a folder that is only in iCloud. `ifence undo` does count that one, because something in it may be fenced. After Control-C, `ifence watch` ends with 130.

## Rules

The syntax is that of `.gitignore`, with one rule on each line. A line that starts with `#` is a remark.

| Rule | What it matches |
|---|---|
| `node_modules/` | Folders of this name, at any depth |
| `/build` | Only next to this file |
| `*.log` | Files as well |
| `docs/**/cache/` | At any depth below `docs` |
| `!old/node_modules/` | An exception. Later lines win over earlier ones. If there are more folders of that name inside, add `!old/node_modules/**` |

- Nothing in a folder that stays out can go to iCloud, as in git: next to the rule `build/`, the exception `!build/keep/` has no effect.
- A `.icloudignore` in a subfolder counts from there down and wins over the files above it. If you delete it, the rules above apply there again.
- If the file you delete has exceptions, or could not be read, the rules above may now match what it protected. So they wait for a new approval first. That works while the app or `ifence watch` is running. The app also remembers which exceptions you have approved, and notices at its next start if they are gone.
- What the app calls the list of a folder is its `.icloudignore`. Most ticks change that file. A new line goes to the end, but above exceptions that stand there. So what you put back in iCloud stays there. A new exception goes to the very end, and so does the line for one certain folder or file, or for everything (`/*`). All other lines stay as they are. The app changes the `.icloudignore` of the folder that you added, not those further down. Only what you put back in iCloud gets its line in the lowest one on the way to it, because that one wins.
- Whoever types a path in the field of the app, such as `web/build`, gets the line for exactly that folder or file.
- Upper and lower case are the same for the letters A to Z, as in git.
- **Rules count only after you approved them.** When a `.icloudignore` changes, nothing new is fenced in its folder until you have seen what has changed and said yes to it. The app marks the lines that are new or gone, and can undo the change in the list of the folder that you added. Further down, you change the file back yourself. What you change in the app itself, you approve with its button. Items that are fenced already stay fenced, even if no rule matches them any more. Some editors write a new file when you save. Then you approve again, even if the rules are the same.
- `.gitignore` is never read and never changed. Files such as `.env` are not in git, so iCloud may hold their only backup. If your `.icloudignore` is the same file as `.gitignore`, under a second name (a hard link), the app does not write into it.

These are skipped, and the app says why: symbolic links, items that are not fully downloaded, items that another tool has marked, items that you may not change, and files with a second name (hard links). A folder that iFence looks after is never fenced itself. So when you keep out all of a folder from Finder, iFence looks after the one around it, such as iCloud Drive, and adds a line for this one there. Nothing is ever downloaded, deleted, moved or renamed.

A `.icloudignore` that is only in iCloud cannot be read, so nothing in its folder is fenced. Open it once in any editor to download it. If a watched folder loses its own `.icloudignore`, the app tells you and offers what was in it.

If you move or rename a watched folder, the app finds it again as long as it stays on the same disk and in iCloud, and asks whether to go on with it.

## Check it on your iCloud Drive

The automated tests use temporary folders and cannot see iCloud. Please try these steps once. They use a folder of their own, so your projects are safe.

Prepare it in Terminal, and wait until iCloud.com shows `fence-test` with `app/index.js` and `app/node_modules/a.txt`:

```
cd ~/Library/Mobile\ Documents/com~apple~CloudDocs
mkdir -p fence-test/app/node_modules
echo 1 > fence-test/app/index.js
echo 1 > fence-test/app/node_modules/a.txt
```

1. **Cancel changes nothing.** Open iFence, press Choose Folder… (or Add Folder…, if you have added one before) and pick `fence-test`. The window shows `app/node_modules` with a tick. Press Cancel.
   *Expected:* the window looks the same as before. `ls -a fence-test` shows no `.icloudignore`. iCloud.com still shows `node_modules`.
2. **Adding a folder.** Do the same again, but press "Remove 1 Item from iCloud".
   *Expected:* `node_modules` disappears from iCloud.com, and `index.js` stays. Give it a few minutes and reload the page. In Finder, `node_modules` is still there and marked as ignored. There is no second folder such as `node_modules 2`. If there is one, see "Limits". Then press Show List.
3. **New folders.** Run `mkdir -p fence-test/app2/node_modules && echo 1 > fence-test/app2/node_modules/b.txt`.
   *Expected:* within 5 seconds, `app2/node_modules` is on the list in the window and under Recent in the menu. It does not appear on iCloud.com. There is no notification.
4. **A list that something else has changed.** Run `echo 'dist/' >> fence-test/.icloudignore`.
   *Expected:* one notification, an exclamation mark in the icon, and "Its list was changed" in the menu. A click on the notification opens the window, and `dist` is marked as new there. After Accept the Changes, the icon is back to normal.
5. **Something else.** Run `mkdir -p fence-test/app/out && echo 1 > fence-test/app/out/c.txt`, and wait until iCloud.com shows the folder. In the window, choose Keep Something Else Out…, pick `out` in `app` and press "Remove 1 Item from iCloud". Then take the tick beside `dist` away and press Take Off the List.
   *Expected:* `out` disappears from iCloud.com, without a notification. `ls -a fence-test` still shows one `.icloudignore`, and no second one such as `.icloudignore 2`.
6. **Putting something back.** Take the tick beside `app2/node_modules` away and press "Put 1 Item Back in iCloud".
   *Expected:* the triangle in the question shows the lines that are added to `.icloudignore`. Afterwards the folder appears on iCloud.com and stays there.
7. **Restart.** Turn on Open at Login, in the window or in the menu. If the menu says that it waits for you in System Settings, turn iFence on in General > Login Items there. Restart the Mac, then run `mkdir -p ~/Library/Mobile\ Documents/com~apple~CloudDocs/fence-test/app3/node_modules`.
   *Expected:* the icon appears by itself, without a window, and `app3/node_modules` is listed under Recent.
8. **Moving the folder.** Rename `fence-test` to `fence-moved` in Finder.
   *Expected:* one notification. The window says that `fence-test` is now `fence-moved`. After a click on "Go on with", everything goes on as before.
9. **From Finder.** Turn on the Quick Action as described in "The app". Quit iFence. Then right-click `app` in `fence-moved` and choose Quick Actions > Keep Out of iCloud….
   *Expected:* iFence starts, and its window is in front and asks "Keep “app” out of iCloud?". In Finder, the folder is still in its place. After "Remove 1 Item from iCloud", `app` disappears from iCloud.com. Then take its tick away and press "Put 1 Item Back in iCloud": `app` comes back with `index.js`, but without `node_modules` and `out`.
10. **The window.** Close it and open iFence once more from Applications. Then drag another folder onto the window, and press Cancel. Then press Command-Q.
    *Expected:* the window comes back. The page of the other folder opens. The app asks before it quits.

To clean up, choose Remove from iFence… and Put Back in iCloud, then delete the folder. The row about the empty folder in the table below still needs it, so try that first.

If you keep projects on a Desktop or in a Documents folder that syncs to iCloud, do steps 1 and 2 there as well. The app should accept such a folder, but nobody has tried it.

## Not proven yet

These need a real iCloud account, a click in Finder, a restart or a second Mac, so nobody has tested them. The last column helps if it does not work.

| Question | What is known | How to find out | If it fails |
|---|---|---|---|
| Does the app open on a Mac that downloaded the disk image? | macOS blocks it at first, as "The app" explains. The app runs on Macs with both kinds of processor, but on none of them had a browser downloaded it | Download the disk image on another Mac and follow the steps | Build it on that Mac with `./build-app.sh`, then drag `build/iFence.app` to Applications |
| Does the app stay without a window when macOS opens it at login? | macOS tells an app when it is opened at login, and iFence then opens no window. This was tried with the message that macOS sends, not with a real login | Step 7 above | Close the window. Nothing else is different |
| Does Open at Login keep working after you rebuild or update the app? | It did once, on macOS 27.3: after an update and a restart, the app was open again. But an app that is signed ad hoc is a different app for macOS after every change to its code. An identical build in the same folder stays the same app. After you move the project, it may count as a different one | Turn it on, change something, rebuild, replace the app, restart | Turn Open at Login off and on again, add the app yourself in System Settings > General > Login Items, or sign with your own certificate |
| Does macOS ask again for access to Desktop or Documents after you rebuild or update the app? | Probably, for the same reason. For iCloud Drive it did not, on macOS 27.3 | Do that and open the app | Allow it again, or sign with your own certificate. If macOS refuses access without asking, `tccutil reset All local.ifence` makes it ask again |
| Does the approval reach your other Macs? | Probably not: macOS does not mark this attribute for syncing. If it does, it does not count there, because it covers the folder on this Mac only | On another Mac: `xattr -p local.ifence.approved .icloudignore` | Nothing to do. You review the rules once on every Mac in any case |
| Does the window of iFence come to the front after a click on the Quick Action? | A click in Finder has reached the app on this Mac. The window was only tried with a program that stands in for Finder | Step 9 above | Click the icon in the menu bar and choose Open iFence. If "Keep Out of iCloud" is missing under Quick Actions > Customize, open the app once from Applications. If the entry has an older name after an update, log out and in again |
| What becomes of the files on this Mac when somebody deletes the empty folder on another device, after everything in it was kept out? | Nobody knows, so the app warns about it. iCloud may delete the folder here too, and those files have no other copy | After step 9, right-click `fence-moved`, choose Keep Out of iCloud… and press the button. Then delete the empty folder on iCloud.com, and look at it in Finder | Do not delete such a folder on another device |
| What becomes of a shared folder that you keep out? | Those you share it with lose it. Whether the invitation still counts after you put it back is not known | Share a test folder with somebody first | Share it again |
| Does the `.icloudignore` stay one file when the app changes it? | What goes to the end is written into the file as it is. If you take a rule away, or a new one goes above exceptions, the app writes a new file, and macOS exchanges the two in one step. On this Mac, tags, permissions and the date of creation stay. Nobody has tried it in iCloud Drive | Steps 5 and 6 above | Delete the second file, and change the rules in an editor |
| Does the command line tool run when the app was downloaded? | macOS asks once about a downloaded app, as "The app" explains. Whether that counts for the tool inside it too is not known | Turn on Command line tool on such a Mac, and type `ifence` in a new Terminal window | Build it on that Mac with `./install.sh` |
| Does macOS show the notifications? | Others have reported that macOS 27 may refuse those of an app that is signed ad hoc, without asking you | Step 4 above | The icon and the menu show the same. Or sign with your own certificate |

**Your own certificate** should keep the identity of the app the same across builds. This has not been tried here either. Create one in Keychain Access with Certificate Assistant > Create a Certificate, as a self-signed root for code signing. Then build with its name. Decide this before you turn on Open at Login. Everybody you give the app to can read what the certificate says about you.

```
SIGN_IDENTITY="My Certificate" ./build-dmg.sh
```

## Limits

- **iCloud can rename a fenced folder.** This happened here to one of 194 folders, several times, while iCloud was still removing them: it gave the folder with the files the name `node_modules 2` and put an almost empty `node_modules` in its place. iFence tells you, and `ifence check` does too, but it renames nothing itself. Wait until iCloud has finished syncing. Then keep the folder with your files, delete the others with this name, and give it its old name. Others have reported the same when a folder was allowed to sync again. iFence says nothing about that.
- Single files are kept out by the same mechanism, but on iCloud Drive only folders have been tried.
- A fenced folder stays fenced when you rename it. A copy made with `cp -R` is fenced too, and so is what comes out of an archive made with `tar` or `ditto`. The mark gets lost with `zip` and `rsync -a`. Copies and archives made in Finder were not tried.
- If you move a synced item into a fenced folder, it probably disappears from iCloud too.
- All of a folder can only stay out as one if iFence looks after the folder around it. That is not possible when it looks after this folder itself already, or after another one in the folder around it. Then it keeps out everything that lies in the folder, one by one: the empty folder stays in iCloud, and a new file in it can be in iCloud for a moment, or longer if iFence is not open.
- When very many files leave iCloud at once, macOS works on that for a long time: on one Mac it got through about 30,000 files an hour. For some minutes of it, no app there could show the window for opening or saving a file. That ends by itself. Leave the Mac on and online.
- If you exclude `.git`, iCloud no longer holds your history. Push it somewhere first.
- `?` and `[a-z]` stand for one character, also in Thai. In git, they stand for one byte.

If the app cannot read a folder, its menu says so. Click that line. The window then explains where to allow access in System Settings.

## Remove it

Fenced items stay fenced when the app is gone, so let them sync first:

1. For each folder, choose Remove from iFence… in the menu with the three dots, then Put Back in iCloud. `ifence undo` does the same.
2. In Settings, turn off Open at login and the two switches under Terminal. Then quit the app.
3. Let macOS forget which places the app may read: `tccutil reset All local.ifence`. This works only while the app is still there.
4. Delete the app, and remove its settings with `defaults delete local.ifence`. If you have only the command line tool, delete `~/.local/bin/ifence`, and `_ifence` in `$HOMEBREW_PREFIX/share/zsh/site-functions`, or in `~/.local/share/zsh/site-functions` without Homebrew. For the Quick Action, macOS also keeps a folder `local.ifence.finder` in `~/Library/Containers` and an empty one in `~/Library/Application Scripts`. Nothing of yours is in them, only links to folders such as your Desktop. Both can stay: macOS does not let you delete the first one in Terminal.
5. Two things stay, and do no harm: the hidden file `.icloudignore` in your folders, and what you pasted into Terminal for `ifence`, which is at the end of `~/.zshrc`. You can delete both yourself. But other programs in `~/.local/bin` may need the line with that folder.

Without the app and the tool, this lets everything in a watched folder sync again:

```
find "/path/to/the folder" -xattrname local.ifence -exec xattr -d 'com.apple.fileprovider.ignore#P' {} \;
```

## Development

```
./test.sh
```

This runs everything that can be tested without iCloud. It takes a few minutes the first time, and less after that. GitHub runs it as well, for every push to `main` and every pull request (`.github/workflows/ci.yml`). It shows no window and leaves your settings alone. But somebody has to be logged in at the screen of the Mac, because the pages of the app are drawn all the same. `swift test` runs only the tests of the code. Linker warnings about a missing search path or a newer version of macOS are normal with the Command Line Tools. A warning about a reentrant operation in an `NSTableView` delegate comes from the lists of SwiftUI itself.

| Folder | Content |
|---|---|
| `Sources/FenceCore` | Rules, scanning, attributes, watching. Prints nothing and asks nothing |
| `Sources/ifence` | The command line tool |
| `Sources/FenceApp` | The app |
| `Sources/FinderAction` | The Quick Action in Finder. It only hands the folders to the app |
| `Tests` | Tests of the core and the tool, and of every page of the app |
| `Icon` | The app icon. `AppIcon.icon` is the original, the files beside it are made from it. `AppIcon.png` is only the picture at the top of this page. The folder `FinderAction` holds the small picture of the Quick Action |
| `installer` | The window of the disk image: its picture, and in `window-layout`, a `.DS_Store` of Finder, its size and the places of the icons. And `_ifence`, which tells zsh what the Tab key completes |

`./build-app.sh` builds only the app, for this Mac, into `build/iFence.app`.

**To release a version,** commit everything on `main`, then enter this with the new number. The tag needs the v and three numbers, otherwise nothing happens:

```
git push origin main && git tag v1.2.0 main && git push origin v1.2.0
```

GitHub then runs the tests, builds `iFence.dmg` and puts it on the page of releases, with the text in `.github/release-notes.md` (`.github/workflows/release.yml`). That takes about a quarter of an hour, and the page Actions shows how far it is. If anything fails, nothing is published. If that was only chance, choose Re-run failed jobs there. Otherwise repair it and take the next number, because the old tag stays. The app gets the number of the tag. What you build yourself has the number 1.0.

The truth is on disk. A fenced item has the ignore attribute and `local.ifence` with the time. An approved rule file has `local.ifence.approved` with a fingerprint of its content and its folder, so a copy in another folder has to be approved there. For each watched folder, the app stores its path, the number by which macOS finds it again after a move, and the rules that you approved last, so that it can show what others have changed. It also stores whether it is paused. That is all.

To see pictures of all pages, but not of the menu, name a folder: `FENCE_PICTURES=/tmp swift test --filter ScreenTests`.

To change the app icon, open `Icon/AppIcon.icon` in Icon Composer, which comes with Xcode. Then make the other files from it. Only the first command needs Xcode:

```
DEVELOPER_DIR=/Applications/Xcode.app xcrun actool "$PWD/Icon/AppIcon.icon" --compile "$PWD/Icon" --app-icon AppIcon --platform macosx --minimum-deployment-target 13.0 --output-partial-info-plist /dev/null
sips -s format png Icon/AppIcon.icns --out Icon/AppIcon.png
```

The icon in the menu bar is a drawing of its own, `MenuBarIcon` in `Sources/FenceApp/PanelView.swift`. So is the picture of the Quick Action. It is there twice, black and white, because Finder does not color it to fit the menu. Its two drawings lie in `Icon/FinderAction/Assets.xcassets`. After a change, compile them, again with Xcode:

```
DEVELOPER_DIR=/Applications/Xcode.app xcrun actool "$PWD/Icon/FinderAction/Assets.xcassets" --compile "$PWD/Icon/FinderAction" --platform macosx --minimum-deployment-target 13.0
```

A test fails when these icons no longer match the drawings in `Icon/AppIcon.icon/Assets`. The test does not see what you set in Icon Composer, such as the size of the cloud.

## License

[MIT](LICENSE)
