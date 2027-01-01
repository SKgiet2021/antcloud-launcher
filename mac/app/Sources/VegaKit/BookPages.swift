/// How things are done in Windows. Read by Book.swift. One page per block, blocks separated by an empty line.
extension Book {
    static let pages = #"""
    # Snap halves and quarters
    words: snap, split screen, side by side, left half, right half, half screen, half of the screen, quarter of the screen, corner of the screen, left side of the screen, right side of the screen, adha screen, side me karo
    on: 10, 11
    Use place to put the window left, right, full, normal or minimize. By mouse: drag the window by its title bar to the left or right edge at half the screen height, stay until a pale preview of that half appears, then let go. For a quarter, drag to a corner and drop on the preview. If Windows offers other windows for the free space, click elsewhere. If nothing on the screen does it: press escape. It worked when the window fills that half or quarter, touching the screen edge.

    # Maximise a window and see that it is full
    words: maximize, maximise, full screen, fill the screen, whole screen, window bigger, bada karo, poori screen
    on: 10, 11
    Use place with full to maximise the window. Or double-click the title bar or click the square Maximize button at the top right, the middle button between dash and X. A maximized window fills the screen down to the taskbar and its top-right button becomes two overlapping squares, Restore. If it is already full, a click there makes it small again, so look first. If nothing on the screen does it: F11 in a browser hides tabs and taskbar as true full screen, which is different.

    # Minimise or close a window
    words: minimize, minimise, close window, close app, shut window, chhota karo
    on: 10, 11
    Use close to close a window, or place with minimize to minimise. By mouse: click the dash at top right to minimise; it disappears but its icon stays on the taskbar. Hover that icon for a preview and click it to bring the window back. To close, click X. If the app asks to save, choose Save or Don't Save before it closes. If nothing on the screen does it: Alt+F4 closes the window you clicked last; with no window active it opens "Shut Down Windows": press Esc there, never OK.

    # Bring back a window that is off the screen
    words: off screen, lost window, move window, missing window, window gayab, screen se bahar
    on: 10, 11
    Use place with full or normal to bring it back into view. If the window is maximized, choose Restore first. By mouse: point at the window's taskbar icon, right-click the small preview and click Move, then drag it back; click the title bar if needed. It worked when the whole title bar is on screen and you can drag it. If nothing on the screen does it: press Alt+Space (may open Copilot instead), use the arrow keys to push the window back, and press Enter when it is visible.

    # Switch between open windows
    words: switch window, switch to other window, alt tab, other window, window badlo
    on: 10, 11
    Use open with the window's name, or click the window's icon on the taskbar; if the app has several windows, small previews appear, click the right one. To see everything at once, click the Task View button on the taskbar and pick a window. It worked when that window is in front. If nothing on the screen does it: pressing "alt+tab" once jumps to the window used just before.

    # Virtual desktops
    words: virtual desktop, second desktop, multiple desktops, task view, new desktop
    on: 10, 11
    Click the Task View button on the taskbar to see your desktops and open windows. Click New desktop to add one, then click a desktop thumbnail to switch to it. To rename a desktop, select its name in Task View and type. To close one, point at its thumbnail in Task View and click the X that appears; windows move to the neighbouring desktop.

    # Show the desktop
    words: show desktop, hide all windows, minimise all, minimize all, desktop dikhao
    on: 10, 11
    Click the narrow strip at the far right end of the taskbar, past the clock and notification icons; all windows hide and the desktop shows. Click the strip again to bring the windows back. On Windows 10 you can also right-click the taskbar and choose Show the desktop. On Windows 11, if the strip does nothing, turn on Taskbar behaviors > Select the far corner of the taskbar to show the desktop in Taskbar settings.

    # Taskbar in Windows 10
    words: taskbar
    on: 10
    Right-click an empty part of the taskbar and choose Taskbar settings. Turn on Automatically hide the taskbar in desktop mode to make it slide away, or turn on Lock the taskbar to stop accidental moves. Under Notification area choose Select which icons appear on the taskbar. To check auto-hide, move the pointer to the bottom edge; the bar returns.

    # Taskbar in Windows 11
    words: taskbar
    on: 11
    Right-click an empty part of the taskbar and choose Taskbar settings, or open_setting "taskbar". Under Taskbar behaviors set Taskbar alignment to Left or Center, and turn Automatically hide the taskbar On to hide it until the pointer touches the bottom edge. Under Taskbar items turn Task view or Widgets On or Off; Search is a list with Hide, Search icon only and Search box. To show a hidden tray icon, open Other system tray icons and turn its app On.

    # Start menu in Windows 10
    words: start menu, pin to start
    on: 10
    Use open to start an app by name, or click Start at the left of the taskbar; the Start menu opens. Every app stands in the list from A to Z, tiles are to the right of it; click one to open it. Right-click an app and choose Pin to Start or Unpin from Start; right-click a tile to Resize or Unpin from Start. Use the search box beside Start to find apps and files by typing. If nothing on the screen does it: type the app's name as soon as the menu is open and press Enter.

    # Start menu in Windows 11
    words: start menu, pin to start
    on: 11
    Use open to start an app by name. Or click the Start button on the taskbar. Type an app name in the Search box at the top. Scroll to All for every app, shown as Category, Grid or List (older builds: All apps); click an app to open it. Right-click an app and choose Pin to Start, Unpin from Start, or Pin to taskbar. To remove a pinned app, right-click it and choose Unpin from Start. If nothing on the screen does it: press the Windows key alone.

    # Make a new folder or rename a file
    words: new folder, create folder, make folder, rename, rename file, naam badlo, naya folder
    on: 10, 11
    Open File Explorer, open the place for the folder, and click Home > New folder (Windows 11: New > Folder). Type the name and click elsewhere. To rename an item, use rename_file, or right-click it and choose Rename, type the new name and click elsewhere. Check the new name appears in the list; when renaming a file keep its ending such as .txt unless you change it. If nothing on the screen does it: press Ctrl+Shift+N for a new folder, or F2, type the new name and press Enter.

    # Copy or move files and folders
    words: copy file, move file, copy folder, move folder, cut paste, file into folder, files to folder, file shift karo
    on: 10, 11
    Use move_file to move a file or folder to a folder. By mouse: right-click the item and choose Copy or Cut. Open the destination folder, right-click empty space and choose Paste. For a move check the item is no longer in the old folder; for a copy check it is in both places. If nothing on the screen does it: select the file or folder, press Ctrl+C to copy or Ctrl+X to cut, open the destination folder and press Ctrl+V.

    # Delete a file to the Recycle Bin and bring it back
    words: delete file, delete folder, recycle bin, restore file, undo delete, wapas lao
    on: 10, 11
    Use delete_file to move a file or folder to the Recycle Bin; click Yes if asked. Or right-click it and choose Delete. It moves to the Recycle Bin, not gone for good. To bring it back, use open_bin for the Recycle Bin, select the item and right-click > Restore (or use Restore all items). It returns to its old folder; check it. Items deleted from a USB drive or network folder may not be in the Recycle Bin. If nothing on the screen does it: press Delete on the file or folder.

    # Search for files in File Explorer
    words: search file, find file, where is file, look for file, explorer search, file dhoondo
    on: 10, 11
    Open File Explorer and go to the folder or drive to search, such as This PC for the whole computer. Click the search box at the top right (Windows 10) or top (Windows 11) and type part of the name. Double-click one to open it, or right-click for Open file location. In Windows 11 you can click Search options to limit to documents or folders, or Clear search to start again. If nothing on the screen does it: press Enter; on Windows 10 results appear only after Enter.

    # Zip and unzip files
    words: zip, unzip, compress file, extract file, extract zip, zip karo, extract karo
    on: 10, 11
    To zip, right-click the item and choose Send to > Compressed (zipped) folder on Windows 10; on Windows 11 use Show more options > Send to > Compressed (zipped) folder or Compress to > ZIP file. A .zip appears beside the original, ready to rename. To unzip, right-click the .zip and choose Extract All, pick a destination, click Extract; the files open in a folder. Double-clicking a .zip also lets you drag items out.

    # Show hidden files and folders
    words: hidden files, show hidden, hidden items, chhupe files
    on: 10, 11
    Open File Explorer and click View at the top. In Windows 11 click Show > Hidden items; in Windows 10 tick Hidden items in the Show/hide group. Hidden files and folders appear faded or with a dimmed icon. To hide them again, repeat and untick Hidden items. It worked when the hidden item becomes visible in its folder.

    # Show file name endings
    words: file extension, file ending, show extension, file name extension
    on: 10, 11
    Open File Explorer and click View at the top. In Windows 11 choose Show > File name extensions; in Windows 10 tick File name extensions in the Show/hide group. Names now include endings such as .txt, .jpg or .exe. To hide them again, untick the same option. Check a known file now shows its full name.

    # Sort files by name, date, size or type
    words: sort file, sort folder, sort by date, sort by size, sort by name, newest file, biggest file, file sort karo
    on: 10, 11
    Right-click empty space in the folder and choose Sort by, then pick Name, Date modified, Type or Size; Windows 11 may need Show more options first. You can also click View > Sort by (Windows 10) or the button Sort at the top (Windows 11). Clicking a column heading in Details view toggles ascending and descending order, shown by a small arrow. Confirm the list is now in the order you picked.

    # See file sizes and properties
    words: details view, file size, folder size, file properties, how big folder, how big file, file ki size
    on: 10, 11
    Select View > Details to list items in columns with Size and Date modified. To see a folder's total size or more about an item, right-click it > Properties; the Properties box shows Type, Location, Size and dates. Click OK or Cancel to close. It worked when the Size column is readable and Properties opens for the item you chose. If nothing on the screen does it: press Alt+Enter for Properties.

    # Select several files at once
    words: select all file, select several, select multiple, ctrl click, shift click, sab select karo
    on: 10, 11
    Click the first item, or drag a box around the items to select them. Selected items are highlighted or get tick marks; click empty space to clear the selection. If nothing on the screen does it: hold Ctrl and click each other item you want, hold Shift and click the last for a run, or press Ctrl+A to select everything in the folder.

    # Check free disk space
    words: free space, disk space, storage left, space left, kitni jagah bachi
    on: 10, 11
    Open File Explorer and click This PC in the left pane. Under Devices and drives each drive shows a bar and a line such as 120 GB free of 476 GB. For more detail open Settings > System > Storage or open_setting "storagesense", which shows used space by category. It worked when the drive's free amount is visible and not near zero.

    # Select text with the mouse or keyboard
    words: select text, highlight text, select all text, select sentence, select paragraph
    on: 10, 11
    Click where the selection should start, hold the left button and drag to the end. Double-click a word to select it, or triple-click to select a whole paragraph. The selected text gets a coloured highlight; click once to cancel it. If nothing on the screen does it: click the start, hold Shift and click the end to select between, or press Ctrl+A to select all text in the field or document.

    # Copy, cut and paste text
    words: copy text, paste text, cut text, copy paste, copy sentence, copy paragraph
    on: 10, 11
    Select the text, then right-click and choose Copy or Cut. Click where it should go and right-click and choose Paste. It worked when the text appears at the cursor; the original stays for copy, or disappears for cut. If nothing on the screen does it: press Ctrl+C to copy, Ctrl+X to cut and Ctrl+V to paste, or Ctrl+Shift+V to paste without formatting in many apps.

    # Undo or redo an edit
    words: undo, redo, galti wapas
    on: 10, 11
    Many apps have Undo and Redo arrows at the top left or under Edit; click them to undo or redo the last change. Check that the text or picture returns to the earlier look; undo again if you go too far. If nothing on the screen does it: press Ctrl+Z to undo the last change, repeat to step further back; press Ctrl+Y to redo, or Ctrl+Shift+Z in some apps.

    # Find text and replace it
    words: find and replace, replace word, replace text, replace all
    on: 10, 11
    In Word or Notepad click Home > Editing > Replace, or the Edit menu's Find and Replace, type the Find what and Replace with text, then click Replace or Replace All. Check the match count or the changed text. Browsers only find, they do not replace page text. If nothing on the screen does it: press Ctrl+F, type the words to find and press Enter to jump to the next match; Esc closes the box; Ctrl+H opens Replace and Ctrl+Z undoes Replace All.

    # Clipboard history
    words: clipboard history, copy history, copied before
    on: 10, 11
    Use open_setting "clipboard", or Settings > System > Clipboard. Turn Clipboard history On; copied text, pictures and links are kept, up to 25 recent items. To clear saved items, click Clear under Clear clipboard data. To paste copied items, right-click where they should go and choose Paste. It worked when the toggle stays On. If nothing on the screen does it: press Ctrl+V for the newest item; the panel listing all items opens with a keyboard shortcut this remote cannot send.

    # Insert an emoji or symbol
    words: emoji, smiley, special symbol, touch keyboard
    on: 10, 11
    Click where the cursor should be. On Windows 10 right-click the taskbar and tick Show touch keyboard button; on Windows 11 open Settings > Personalization > Taskbar > System tray icons and set Touch keyboard to Always. Click the Touch keyboard icon in the tray, then the emoji or smiley button on the keyboard, and click an emoji to insert it. The symbols appear in the text; close the touch keyboard with its X.

    # Type a web address
    words: web address, address bar, open website, go to website, open site, website kholo
    on: 10, 11
    Use site to open a website by address or name. Or click the address bar at the top and type the web address such as example.com, or words to search. The page loads and the address bar shows its address; a padlock or site icon on the left tells about the connection. If nothing changes, check the address for typos. If nothing on the screen does it: press Ctrl+L (or Alt+D) to put the cursor in the address bar, then press Enter.

    # Tabs: open, switch, close and reopen
    words: new tab, close tab, reopen tab, closed tab, switch tab, browser tab, tab kholo, tab band karo
    on: 10, 11
    Click the plus button beside the last tab to open a new tab. Click a tab to switch to it, or click the tab's X to close it. The new or restored tab appears in the tab strip and becomes active. If nothing on the screen does it: press Ctrl+T for a new tab, Ctrl+Tab and Ctrl+Shift+Tab to cycle through tabs, Ctrl+W to close the tab, and Ctrl+Shift+T to reopen the last closed tab in Chrome, Edge or Brave while the browser is open.

    # Zoom a web page
    words: zoom page, page zoom, zoom website, page too small, zoom browser, zoom in, zoom out
    on: 10, 11
    Click the menu at the top right (three dots; in Brave three lines) > Zoom and click plus or minus; the value shows the current zoom. Zoom remembers the level for that website. Confirm text and pictures get larger or smaller and the zoom percentage changes. If nothing on the screen does it: press Ctrl and + to zoom in, Ctrl and - to zoom out, and Ctrl+0 to reset to 100 percent.

    # Browser history and downloads
    words: browser history, download history, clear history, my downloads, past sites, downloads dikhao
    on: 10, 11
    Open the browser menu > History, or choose Downloads from the menu. History lists visited pages by time; click one to reopen it. In Downloads click Show in folder to locate a saved file, or click the file name to open it. Confirm the expected page or file is listed. If nothing on the screen does it: press Ctrl+H to open History and Ctrl+J to open Downloads in Chrome, Edge and Brave.

    # Bookmark or favourite a page
    words: bookmark, add to favorites, save page, bookmark karo
    on: 10, 11
    Open the page and click the star icon in the address bar; in Edge the star is called Favorites. Choose the folder and name, then click Done (or Save). Click a bookmark or favourite on the bar to open that page again. Confirm the star fills and the page is saved. If nothing on the screen does it: press Ctrl+D to bookmark the page, or Ctrl+Shift+O to open the bookmark manager and check it is listed (in Edge Favorites).

    # Find words on a web page
    words: find on page, search page, page me dhoondo
    on: 10, 11
    Open the browser's menu and click its Find entry; a find box opens at the top right of the browser. Type the word or phrase; the page highlights matches and shows a count such as 1 of 5. Close the box with its X. It worked when the page jumps to a highlighted match and the count matches what you expected. If nothing on the screen does it: press Ctrl+F, Enter for the next match, Shift+Enter for the previous one, and Esc to close the box.

    # Open a private browsing window
    words: incognito, inprivate, private window, private browsing
    on: 10, 11
    Open the menu at the top right (three dots; in Brave three lines): choose New Incognito window in Chrome, New InPrivate window in Edge, or New Private window in Brave. The window is dark or marked Incognito, InPrivate or Private; use close for each window to end the session. Downloads and bookmarks you add there are still saved on the PC. If nothing on the screen does it: press Ctrl+Shift+N in Chrome, Edge or Brave to open a private window for that browser.

    # Make a browser full screen
    words: browser full screen, video full screen, f11, hide toolbar, fullscreen
    on: 10, 11
    Click the menu at the top right and choose Full screen; the tab strip and address bar disappear and only the page shows. A video in full screen has its own leave full screen button. Confirm the page fills the monitor with no browser toolbar. If nothing on the screen does it: press F11 in Chrome, Edge or Brave to enter full screen and F11 again to leave; a video in full screen is left with Esc.

    # Chrome site settings for one page
    words: chrome site settings, camera permission website, microphone permission, block notifications, site settings
    on: 10, 11
    On the page, click the icon left of the address bar (View site information) > Site settings. Change the permission in the list, such as Camera, Microphone, Location, Notifications or JavaScript, to Allow, Block or Ask. For all sites open the three-dot menu > Settings > Privacy and security > Site settings and choose a category. Reload the page to test. The icon and saved value show the new choice.

    # Edge site permissions for one page
    words: edge site permissions, camera permission website, microphone permission, allow notifications edge, site permissions
    on: 10, 11
    On the page, click the lock or View site information icon left of the address bar, then open Permissions for this site. Set Camera, Microphone, Location or Notifications to Allow, Block or Ask, then reload the page. For all sites open Settings and more > Settings > Privacy, search, and services > Site permissions > All permissions. Cookies have their own page: Privacy, search, and services > Cookies.

    # Brave site settings and Shields for one page
    words: brave site settings, shields, camera permission website, microphone permission, site permissions brave
    on: 10, 11
    Click the tune or site information icon left of Brave's address bar, choose Site settings, set Camera, Microphone, Location or Notifications to Allow or Block, then reload. For all sites open Menu > Settings > Privacy and security > Site & Shield Settings and pick the permission. The lion icon on the right controls Shields blocking for the current site. Confirm the saved setting and reloaded page behave as chosen.

    # Change the volume in Windows 10
    words: volume, sound level, mute, awaaz kam karo, awaaz badhao
    on: 10
    Use volume or mute to set the PC's sound. Or click the speaker icon in the notification area at the bottom right; if it is hidden, click the small Up arrow first. Drag the slider left or right; the number beside it is the volume. Click the speaker sign left of the slider to mute, and again to unmute. For the volume of single apps right-click the speaker icon and choose Open Volume mixer. It worked when the number shows the level you wanted.

    # Change the volume in Windows 11
    words: volume, sound level, mute, awaaz kam karo, awaaz badhao
    on: 11
    Use volume or mute to set the PC's sound. Or click the speaker, network or battery icon at the bottom right to open Quick Settings. Drag the volume slider left or right; the value changes as you drag. Click the speaker icon beside the slider to mute and click it again to unmute. Click the arrow beside the volume slider to choose another sound output. Confirm the slider shows the level you set and sound plays.

    # Choose where sound comes out
    words: output device, sound device, sound output, switch to headphones, switch to speakers, speaker select karo
    on: 10, 11
    Use open_setting "sound", or Settings > System > Sound. In Windows 11 choose the device under Output; in Windows 10 choose it under Output > Choose your output device. You can also click the speaker icon, then the arrow or chevron beside the volume slider, and pick the device. Play a sound and confirm its level meter moves and audio comes from the chosen speakers or headphones.

    # Turn one app's volume up or down
    words: volume mixer, app volume, per app sound, app ki awaaz, mute app
    on: 10, 11
    On Windows 10 right-click the speaker icon and choose Open Volume mixer, or Settings > System > Sound > Advanced sound options > App volume and device preferences. On Windows 11 open open_setting "apps-volume", or Settings > System > Sound > Volume mixer. Turn up the sliders for System and the app, and click a muted speaker (red slash or x). Play audio in the app and confirm its slider moves and sound is heard.

    # Choose and test the microphone
    words: test microphone, choose microphone, input device, mic test, change microphone
    on: 10, 11
    Use open_setting "sound", or Settings > System > Sound. Under Input choose the microphone. On Windows 10 the bar Test your microphone moves when someone speaks, and Device properties has the volume. On Windows 11 click the arrow > beside the device, then Start test, speak, and Stop test. It worked when the right microphone is chosen and the bar moves while someone speaks.

    # Turn on night light
    words: night light, nightlight, blue light, warm screen, reading mode, warmer color
    on: 10, 11
    On Windows 10 the switch Night light stands on Settings > System > Display. Its page Night light settings (open_setting "nightlight") has a button Turn on now, which then reads Turn off now, a Strength slider and Schedule night light. On Windows 11 open Settings > System > Display > Night light and click Turn on now or the switch. The stream may not show the warmer colour, so trust the switch or the button's words.

    # Change brightness in Windows 10
    words: brightness, screen dim, screen bright, roshni, brightness kam karo
    on: 10
    Click the action center icon at the bottom right, then drag the Brightness slider. Or open Settings > System > Display and move the slider Change brightness for the built-in display if shown. On an external monitor the slider may be missing; use the buttons on the monitor itself. The screen gets brighter or dimmer as you drag; confirm the slider stays at the level you chose.

    # Change brightness in Windows 11
    words: brightness, screen dim, screen bright, roshni, brightness kam karo
    on: 11
    Click the network, speaker or battery icon at the bottom right to open Quick Settings. Drag the Brightness slider; the sun icon shows the level. Or open Settings > System > Display and move Brightness. On an external monitor the slider may be missing; use its buttons. Confirm the screen brightness changes and the slider stays at the new position.

    # Change the screen resolution
    words: resolution, screen size, sharp screen, resolution badlo
    on: 10, 11
    Open Settings > System > Display (open_setting "display"). Open Display resolution and choose the entry marked Recommended, or another size if asked. Click Keep changes when Windows asks; if the picture goes wrong, wait and it reverts. Text and icons should become the right size for the screen and the dropdown shows the chosen resolution.

    # Change refresh rate in Windows 10
    words: refresh rate, hz, 60hz, 120hz, 144hz
    on: 10
    Open Settings > System > Display > Advanced display settings. Pick the monitor under Choose display, then under Refresh rate choose the highest rate it offers, such as 60 Hz or 144 Hz. The screen may flicker for a moment. Open the same page and confirm Refresh rate shows the value you picked.

    # Change refresh rate in Windows 11
    words: refresh rate, hz, 60hz, 120hz, 144hz
    on: 11
    Open Settings > System > Display > Advanced display. Under Choose a refresh rate pick the value you want; use the top choice for smooth motion. Display information shows the current resolution and refresh rate. If a rate has an asterisk it changes the resolution. Confirm the refresh rate shown matches your choice.

    # Make text and apps bigger by scaling
    words: scaling, display scale, everything bigger, apps bigger, too small to read
    on: 10, 11
    Open Settings > System > Display. On Windows 11 choose Scale under Scale & layout; on Windows 10 choose Change the size of text, apps, and other items. Pick 125 percent or another value marked Recommended. Close and reopen apps that still look small. Confirm menus and text are the new size and the dropdown shows your percentage.

    # Turn on HDR in Windows 10
    words: hdr, high dynamic range, hdr display, vivid colours, hdr on karo
    on: 10
    Open Settings > System > Display and select the HDR-capable display in Rearrange your displays. Click Windows HD Color settings and check Use HDR says Yes under Display capabilities. Turn Use HDR On. Colours may blink for a moment; confirm the Use HDR toggle stays On and supported HDR video looks brighter.

    # Turn on HDR in Windows 11
    words: hdr, high dynamic range, hdr display, vivid colours, hdr on karo
    on: 11
    Open Settings > System > Display and select the HDR-capable display at the top if there is more than one. Switch HDR On; HDR video streaming is a separate toggle. The display may go black briefly. Confirm HDR is On and the display supports HDR10; on a battery it may turn off by itself.

    # Use several screens
    words: multiple monitors, second monitor, extend display, duplicate screen, do screen
    on: 10, 11
    Open Settings > System > Display (open_setting "display"). Click Identify to see which rectangle is which, drag the rectangles to match the real desk, then click Apply. Under Multiple displays choose Extend for separate desktops, Duplicate for the same picture, or Show only on 1 or 2; ask the owner before that last one, since the stream's picture could go black. Check by moving the pointer off an edge or opening a window on the second screen.

    # Change the desktop background
    words: wallpaper, background, desktop picture, wallpaper badlo
    on: 10, 11
    Right-click an empty desktop area and choose Personalize > Background. Pick Picture, Solid color or Slideshow; for your own picture click Browse and choose the file. Set Choose a fit to Fill, Fit, Stretch, Tile or Center. Or right-click an image file and choose Set as desktop background. Confirm the desktop shows the new picture.

    # Switch to dark mode
    words: dark mode, light mode, dark theme, light theme, dark mode on karo
    on: 10, 11
    Use open_setting "personalization-colors", or Settings > Personalization > Colors. Under Choose your mode select Dark. On Windows 10 use the Choose your color dropdown, or set Windows mode and App mode to Dark. Settings and many apps turn dark at once; confirm the dropdown stays Dark and white windows are now black.

    # Connect to Wi-Fi in Windows 10
    words: wifi, wi-fi, connect to network, wifi chalu karo
    on: 10
    Do not switch off or change the connection a cloud PC is using: the stream would end. Click the network icon at the bottom right; if it is hidden click the Up arrow. Choose the network name, click Connect, type the password and click Next. Choose Yes or No when asked about making the PC discoverable. Or open Settings > Network & internet > Wi-Fi and click Show available networks. Confirm the network name shows Connected and the icon is no longer a disconnected globe.

    # Connect to Wi-Fi in Windows 11
    words: wifi, wi-fi, connect to network, wifi chalu karo
    on: 11
    Do not switch off or change the connection a cloud PC is using: the stream would end. Click the network, sound or battery icon at the bottom right to open Quick Settings. Click Manage Wi-Fi connections beside the Wi-Fi icon, or click the arrow to see networks. Pick the network and click Connect, type the password and click Next. If it is missing click Refresh network list, or use Settings > Network & internet > Wi-Fi. Confirm the network name shows Connected.

    # Pair a Bluetooth device in Windows 10
    words: bluetooth, pair device, bluetooth jodo
    on: 10
    Turn the device on and put it in pairing mode. Open Settings > Devices > Bluetooth & other devices and set Bluetooth On. Click Add Bluetooth or other device > Bluetooth, choose the device, follow the prompt and click Done. Confirm it shows Paired or Connected in the list; audio devices also appear under Sound output.

    # Pair a Bluetooth device in Windows 11
    words: bluetooth, pair device, bluetooth jodo
    on: 11
    Turn the device on and put it in pairing mode. Use open_setting "bluetooth", or Settings > Bluetooth & devices, and set Bluetooth On. Click Add device > Bluetooth, choose the device, follow the prompt and click Done. You can also click the Bluetooth tile in Quick Settings and choose Manage Bluetooth devices. Confirm the device shows Connected or Paired.

    # Turn the screen off sooner in Windows 10
    words: screen timeout, screen off after, turn off screen, sleep time, sleep setting, go to sleep
    on: 10
    Open Settings > System > Power & sleep (open_setting "powersleep"). Under Screen choose a shorter time for When plugged in, turn off after (with a battery also On battery power, turn off after). Leave Sleep on Never: a PC that sleeps ends the stream and cannot be reached any more. Confirm each dropdown shows the time you selected; the screen then turns off after that idle time.

    # Turn the screen off sooner in Windows 11
    words: screen timeout, screen off after, turn off screen, sleep time, sleep setting, go to sleep
    on: 11
    Open Settings > System > Power & battery (open_setting "powersleep") and click Screen, sleep, & hibernate timeouts (older builds call it Screen and sleep). Under Turn my screen off after choose the times for On battery power and Plugged in. Leave Make my device sleep after on Never: a PC that sleeps ends the stream and cannot be reached any more.

    # Change the power plan in Windows 10
    words: power plan, high performance, power saver, power mode, power plan badlo
    on: 10
    Open Settings > System > Power & sleep and click Additional power settings under Related settings; the Power Options window opens. Select Balanced, Power saver or High performance, clicking Show additional plans if needed. The selected radio button marks the active plan. Or click the battery icon and drag the power mode slider if your PC shows it. Confirm the plan stays selected.

    # Change the power mode in Windows 11
    words: power mode, power plan, best performance, battery saver, power mode badlo
    on: 11
    Open Settings > System > Power & battery (open_setting "powersleep"). Under Power mode open the dropdown for Plugged in or On battery and choose Best power efficiency, Balanced or Best performance. Best performance uses more energy and makes laptops warmer; Best power efficiency saves battery. Confirm the dropdown shows your choice.

    # Install an app from Microsoft Store
    words: install app, install program, microsoft store, download app, app install karo
    on: 10, 11
    Click Start and open Microsoft Store, or click its shopping-bag icon on the taskbar. Search for the app in the top Search box. Open its page, click Get, Install or Free, and wait for the progress to finish; paid apps ask the owner to buy first. Click Open to launch it, or find it in Start. It worked when the button becomes Open or the app appears in Library.

    # Uninstall an app
    words: uninstall, remove app, remove program, delete app, delete program, app hatao
    on: 10, 11
    On Windows 11 open Settings > Apps > Installed apps (open_setting "appsfeatures"); on Windows 10 open Settings > Apps > Apps & features. Search or scroll to the app, then in Windows 11 click the three dots > Uninstall; in Windows 10 click the app > Uninstall. Click Uninstall again if Windows asks. Built-in apps may not offer Uninstall. Confirm the app is gone from the list and Start.

    # Choose default apps in Windows 10
    words: default apps, default browser, default pdf, open with, default app set karo
    on: 10
    Open Settings > Apps > Default apps (open_setting "defaultapps"). Under the categories click Web browser, Email or another category and pick the app. For a file type scroll to Set defaults by app, click the app > Manage, then set each ending or protocol. Click Apply if shown. Confirm the chosen app appears under the category; open a file or link to test.

    # Choose default apps in Windows 11
    words: default apps, default browser, default pdf, open with, default app set karo
    on: 11
    Open Settings > Apps > Default apps (open_setting "defaultapps"). Search for the app by name, open it, and click Set default at the top, or click a file or link type and choose the app. For one file type, type its ending such as .pdf in the search box and pick an app. Confirm the app shows as default; open a file or link to test.

    # Stop apps starting with Windows
    words: startup app, autostart, start with windows, starts by itself, boot speed, startup band karo
    on: 10, 11
    Open Settings > Apps > Startup (open_setting "startupapps") and turn Off the switch for apps you do not need at sign-in. High impact marks a heavy starter. Confirm the toggle or status becomes Off or Disabled; the change applies next sign-in. If nothing on the screen does it: press Ctrl+Shift+Esc, open Task Manager's Startup apps (or Startup) tab (no tabs: click More details first), select the app and click Disable; right-click > Disable also works.

    # Open Task Manager and end a stuck app
    words: task manager, end task, frozen app, app band karo
    on: 10, 11
    Right-click Start > Task Manager to open it. If it opens as a small list without tabs (Windows 10), click More details at the bottom first. On the Processes tab find the app; it may say Not responding. Select it and click End task at the top (Windows 11) or right-click > End task. Confirm Task Manager closes it and reopen the app; unsaved work in it is lost. Avoid ending Windows processes or System. If nothing on the screen does it: press Ctrl+Shift+Esc.

    # Change the date, time or time zone
    words: time zone, set time, set date, change time, change date, wrong time, set clock
    on: 10, 11
    Use open_setting "dateandtime", or Settings > Time & language > Date & time. To set the clock by hand turn Set time automatically Off, click Change next to Set the date and time, set Date and Time and click Change. For the zone turn Set time zone automatically Off and choose from Time zone. Confirm the taskbar clock now shows the new time.

    # Add a language and its keyboard
    words: add language, language pack, keyboard language, install language, bhasha add karo
    on: 10, 11
    Open Settings > Time & language. On Windows 11 choose Language & region and click Add a language under Preferred languages; on Windows 10 open Language and click Add a language. Pick the language, click Next, leave Set as my Windows display language unticked (it would change all menus and sign out) and click Install. Wait for Installed to appear. For a keyboard open the language's options > Keyboards > Add a keyboard; confirm both are listed.

    # Switch the keyboard layout
    words: keyboard layout, switch language, change keyboard, hindi typing, type in hindi, language badlo
    on: 10, 11
    Click the input indicator at the right of the taskbar, such as ENG, and choose the language or layout you want. If it is hidden, click the Up arrow, or turn it on. Windows 10: Taskbar settings > Turn system icons on or off > Input Indicator. Windows 11: Settings > Time & language > Typing > Advanced keyboard settings, untick Use the desktop language bar. Confirm the indicator shows the chosen layout. If nothing on the screen does it: Alt+Shift cycles installed layouts.

    # Allow or block camera access
    words: camera permission, camera not working, privacy camera, camera band karo, camera chalu karo
    on: 10, 11
    Use open_setting "privacy-webcam" (Windows 11: Privacy & security > Camera; Windows 10: Privacy > Camera). Windows 11: turn on Camera access, Let apps access your camera and the switch of the app; for desktop programs also Let desktop apps access your camera. Windows 10: click Change and turn on Camera access for this device, then Allow apps to access your camera and Allow desktop apps to access your camera. Reopen the app and confirm the camera preview works.

    # Allow or block microphone access
    words: microphone permission, mic not working, privacy microphone, mic band karo, mic chalu karo
    on: 10, 11
    Use open_setting "privacy-microphone" (Windows 11: Privacy & security > Microphone; Windows 10: Privacy > Microphone). Windows 11: turn on Microphone access, Let apps access your microphone and the switch of the app. Windows 10: click Change and turn on Microphone access for this device, then Allow apps to access your microphone and the switch of the app. Reopen the app and confirm it hears you.

    # Turn on Magnifier
    words: magnifier, magnify
    on: 10, 11
    Use open_setting "easeofaccess-magnifier", or Settings > Accessibility > Magnifier (Windows 10: Ease of Access > Magnifier). Turn Magnifier On; the screen zooms and a small toolbar appears. Use plus and minus on the toolbar to zoom, and its Views menu to switch Full screen, Lens and Docked. Turn the Magnifier toggle Off to stop. Confirm the zoom and toolbar are gone. If nothing on the screen does it: press Ctrl+Alt+M to switch Full screen, Lens and Docked.

    # Turn on high contrast colours
    words: high contrast, contrast themes, dark high contrast, aankhon ke liye, contrast on karo
    on: 10, 11
    Use open_setting "easeofaccess-highcontrast". On Windows 11 this is Settings > Accessibility > Contrast themes; on Windows 10 it is Ease of Access > High contrast. Pick a theme from the dropdown and click Apply, or on Windows 10 turn the Turn on high contrast toggle On. Wait through Please wait; to stop choose None and Apply, or turn the toggle off. Confirm the screen colours change at once.

    # Make screen text bigger
    words: text size, bigger text, large text, akshar bade karo, text bada karo
    on: 10, 11
    On Windows 11 open Settings > Accessibility > Text size, drag the Text size slider right and click Apply. On Windows 10 open Settings > Ease of Access > Display, drag the Make text bigger slider, then click Apply if shown. Text across Windows grows without changing pictures and icons. For everything bigger use Scale under System > Display. Confirm the preview and menu text are larger.

    # Make the mouse pointer bigger
    words: mouse pointer, cursor size, pointer size, pointer color, bigger cursor, bigger pointer
    on: 10, 11
    On Windows 11 open Settings > Accessibility > Mouse pointer and touch; on Windows 10 open Settings > Ease of Access > Mouse pointer. Drag the Size slider (Change pointer size on Windows 10) to the right until the pointer is easy to see. Under Mouse pointer style choose a colour such as white, black, inverted or a bright colour. Confirm the pointer on screen is larger and the new colour shows.

    # Turn Narrator on and off
    words: narrator, screen reader
    on: 10, 11
    Open Settings > Accessibility > Narrator (Windows 10: Ease of Access > Narrator) and turn the Narrator switch On. Narrator opens its home window and starts reading what is on screen; a voice is heard and its window appears. To stop, turn the same switch Off. Confirm speech stops; if you cannot hear it, check the volume and output device first.

    # See which account is signed in
    words: account info, which account, my account, account type, signed in account
    on: 10, 11
    Use open_setting "yourinfo", or Settings > Accounts > Your info. The page shows the signed-in user name, email and whether the account is Administrator or Standard, plus any picture. Do not change passwords or sign-in details here. If an administrator is needed for a step, tell the owner which screen asks for it. Confirm the account type and name match what the owner said.

    # Where sign-in options are
    words: sign-in option, windows hello, login option, change pin
    on: 10, 11
    Use open_setting "signinoptions", or Settings > Accounts > Sign-in options. This page lists Windows Hello, PIN, security key and password choices and shows which are set up. Only open this page to check what exists or show the owner where it is; do not add, change or remove passwords, PINs or Hello faces. Confirm the list of options is visible and tell the owner what appears.

    # Notifications in Windows 10 and 11
    words: notification, notification band karo
    on: 10, 11
    On Windows 11 open Settings > System > Notifications (open_setting "notifications"); on Windows 10 open Settings > System > Notifications & actions. Turn Notifications (Windows 10: Get notifications from apps and other senders) On or Off, or set single apps in the list below it. Click the clock or bell at the right of the taskbar to open the notification center; Windows 10 uses the speech-bubble icon. Confirm the toggle matches your choice.

    # Turn on Focus assist in Windows 10
    words: focus assist, quiet hours, disturb, priority only, notification off
    on: 10
    Use open_setting "quiethours", or Settings > System > Focus assist. Choose Off for all notifications, Priority only for chosen apps, or Alarms only for alarms alone. Under Automatic rules turn on or off rules such as when duplicating the display or playing a game. When active you receive fewer banners; confirm the chosen level and test with a notification.

    # Turn on Do not disturb in Windows 11
    words: disturb, dnd, focus session, focus assist, notification off
    on: 11
    Open Settings > System > Notifications and turn Do not disturb On. System > Focus is something else, a timer: set Session duration and click Start focus session. You can also click the bell with zZ in the notification center. Set automatic timing under Turn on do not disturb automatically. Banners are silenced; confirm the bell shows it is active.

    # Check for Windows updates or pause them
    words: windows update, check update, pause update, update windows, update status
    on: 10, 11
    Use open_setting "windowsupdate" and click Check for updates (Windows 10: Settings > Update & Security > Windows Update). Wait until Checking finishes; install offered updates or let them download. To pause, choose Pause updates and a length or date; Windows 11 allows up to 35 days, Windows 10 offers Pause updates for 7 days. Confirm the status says You're up to date or shows the pause end date.

    # See installed Windows updates
    words: update history, installed updates, update list, updates dikhao
    on: 10, 11
    Use open_setting "windowsupdate-history"; on Windows 11 this is Settings > Windows Update > Update history, on Windows 10 Update & Security > Windows Update > View update history. The page lists installed updates with names, types and dates. Click an entry or Learn more for details. Confirm the update you expected appears with a successful status and date.

    # Take a screenshot with Snipping Tool
    words: screenshot, screen capture, snip, snipping tool, picture of the screen
    on: 10, 11
    Click Start, type Snipping Tool and open it (on Windows 10 it may be Snip & Sketch). Choose a mode such as Rectangle, Window, Full screen or Freeform (Windows 10: Mode > Rectangular snip and so on), then click New. Drag over the area; the snip opens in the editor and is copied to the clipboard. Click Save as (Windows 10: Save Snip) to keep it; Windows 11 also saves snips in Pictures > Screenshots. Confirm the saved snip appears there and in Snipping Tool.

    # Record the screen with Snipping Tool
    words: screen recording, record screen, video capture, screen record karo, snip video
    on: 11
    Open Snipping Tool from Start. Click the Record button, then click New. Drag a rectangle around the area to record; to record voice turn on the microphone. Click Start, do the action, then click Stop in the small bar or in Snipping Tool. The video opens for review and saves to the Screen Recordings folder; confirm it plays.

    # Record a screen clip with Xbox Game Bar
    words: game bar, record clip, record game, record screen, screen recording, record karo
    on: 10, 11
    Open Xbox Game Bar from Start: click Start, type Xbox Game Bar and select it. In the Home bar choose Widget menu > Capture, then choose Start recording, Take screenshot or Record last. Do the action, then click Stop on the capture bar. Captures save in Videos > Captures; Settings > Gaming > Captures > Open folder shows them. Confirm the clip plays.

    # Print a document or web page
    words: print, print karo, save as pdf, print to pdf
    on: 10, 11
    Open what you want to print and choose Print from the app's File menu or the browser's menu at the top right (three dots; in Brave three lines). In the Print window pick the correct printer, set Copies and other options, and check the preview. Click Print. Confirm the printer shows a job and paper comes out; in the browser check print preview before printing. If nothing on the screen does it: press Ctrl+P.

    # Set the default printer
    words: default printer, choose printer, change printer
    on: 10, 11
    On Windows 11 open Settings > Bluetooth & devices > Printers & scanners; on Windows 10 open Settings > Devices > Printers & scanners. Turn Let Windows manage my default printer Off. Select your printer, then click Set as default (Windows 10: select the printer > Manage > Set as default). Printer status now reads Default. Confirm Default appears under the printer.

    # Word: start, open and save a document
    words: microsoft word, ms word, word document, word file, open docx, word kholo
    on: 10, 11
    Open Word from Start. Choose Blank document to create one, or click a recent file; File > Open opens another. Type in the page area, then click Save; the first save asks for a location and File name, then click Save. For a new copy choose File > Save As and pick a new name or place. The word Saved stands beside the name at the top. With AutoSave On Word saves by itself, and a new file may go to OneDrive instead of the PC. If nothing on the screen does it: press Ctrl+S.

    # Word: change font, size and alignment
    words: word font, font size, make bold, make italic, underline, align text, center text, bullet, word format
    on: 10, 11
    Select the text. On the Home tab use the Font dropdown and Font Size box to change type and size, and click Bold, Italic or Underline. In the Paragraph group click Bullets, Numbering, or an alignment button such as Align Left or Center. To change colour click the Font Color arrow. Confirm the selected text takes the new look. If nothing on the screen does it: press Ctrl+B for bold, Ctrl+I for italic or Ctrl+U for underline.

    # Word: insert a table or picture
    words: word table, insert table, insert picture, add image, table banao
    on: 10, 11
    Click where it should go. On the Insert tab choose Table and move over the grid to pick rows and columns, then click. For an image choose Insert > Pictures > This Device, pick the file and click Insert. Drag a picture's corner handles to resize it. Confirm the table's grid or the picture appears where the cursor was, then click Save. If nothing on the screen does it: press Ctrl+S to save.

    # Word: margins, orientation and print
    words: word margins, landscape, portrait, page layout, print word, margin badlo
    on: 10, 11
    On the Layout tab click Margins and choose Normal or another preset. Click Orientation and pick Portrait or Landscape. To print or make a PDF click File > Print, choose the printer or Microsoft Print to PDF, then click Print. File > Export > Create PDF/XPS also makes a PDF. Confirm the page preview changes and the print or PDF file appears. If nothing on the screen does it: press Ctrl+P to print.

    # Word: find, replace, spell check and comments
    words: spell check, word count, add comment, spelling mistake, spell check karo
    on: 10, 11
    Click Home > Find, or Home > Editing > Replace, then Replace or Replace All. In Review click Spelling & Grammar (or Editor) to check words; click Ignore or Change. Review > Word Count shows counts. To comment select text and click Review > New Comment, type, then click Post comment: it stays a draft until posted. Check corrected words, counts and comments. If nothing on the screen does it: press Ctrl+F to find, Ctrl+H to replace, F7 to check words and Ctrl+Enter to post.

    # Excel: enter data and format cells
    words: excel, spreadsheet, fill color, bold cells, excel kholo
    on: 10, 11
    Open Excel and choose Blank workbook. Click a cell, type a value and click the next cell to move on. Select cells by dragging; on Home use Bold, Fill Color, Font Color, Borders, and alignment buttons. To insert rows or columns right-click a row or column heading and choose Insert. Confirm values land in the intended cells and colours or borders show. If nothing on the screen does it: press Enter or Tab to move on.

    # Excel: add numbers with formulas and AutoSum
    words: excel formula, excel sum, excel add, excel total, autosum, sum column, average, formula lagao
    on: 10, 11
    Click the cell where the total should go. On Home > Editing click AutoSum; Excel writes a SUM formula for nearby numbers. For your own formula type = such as =A1+B1 or =AVERAGE(B2:B9) in the cell. Formulas start with = and show in the formula bar. Confirm the result updates when you change a number. If nothing on the screen does it: press Alt+= for AutoSum and Enter after typing a formula.

    # Excel: currency, percent and column width
    words: currency format, percent format, number format, column width, wrap text, excel format
    on: 10, 11
    Select the cells. On Home open the Number Format dropdown (usually General) and choose Currency, Percentage or another format; use Increase or Decrease Decimal beside it. For wider columns drag the right edge of the column heading, or use Home > Format > AutoFit Column Width. Click Wrap Text to keep long text inside the cell. Confirm numbers show the right symbol or percent sign and columns fit their contents.

    # Excel: sort and filter a list
    words: excel sort, excel filter, sort column, filter column, filter lagao
    on: 10, 11
    Select the data or click one cell inside it. On the Data tab click Sort and choose the column and order, then click OK; tick My data has headers if shown. For filtering click Filter under Data; arrow buttons appear in the headers. Open a header arrow, clear Select All, tick the values to keep and click OK. Confirm only matching rows show, and clear the filter to see all rows again.

    # Excel: freeze top rows and columns
    words: freeze panes, freeze row, freeze column, keep header visible, freeze karo
    on: 10, 11
    On the View tab click Freeze Panes. To keep just the top row choose Freeze Top Row; for the first column choose Freeze First Column. To lock several rows and columns select the cell below and to the right of them, then click Freeze Panes > Freeze Panes. Scroll down and across; the frozen headings stay in view. Choose Unfreeze Panes to release them.

    # Excel: make a chart from data
    words: excel chart, excel graph, insert chart, make chart, make graph, chart banao, graph banao
    on: 10, 11
    Select the cells with the labels and numbers you want to chart. On the Insert tab click Recommended Charts, choose a chart on the Recommended Charts tab to preview it, then click OK. Or click a chart icon such as Insert Column or Bar Chart. Drag the chart to place it and drag a corner to resize. Confirm the chart shows your data; click a label or title to rename it.

    # PowerPoint: start a slideshow file and add slides
    words: powerpoint, new slide, add slide, ppt banao, slide banao
    on: 10, 11
    Open PowerPoint and choose File > New > Blank Presentation, or pick a theme and click Create. On the Home tab click the lower part of New Slide and choose a layout. Click a title or text box and type. Click a slide thumbnail to move between slides, and click Design to choose a theme. Confirm new slides show in the left pane with your text. If nothing on the screen does it: press Ctrl+M to add a slide with the same layout.

    # PowerPoint: insert a picture or shape
    words: powerpoint picture, slide picture, picture slide, image slide, insert shape
    on: 10, 11
    Open the slide where it should go. On the Insert tab click Pictures > This Device, choose the image and click Insert. For a shape click Insert > Shapes, pick one and drag on the slide to draw it. Drag corner handles to resize, and use the Format or Shape Format tab to change style or colour. Confirm the picture or shape sits on the chosen slide; save from File > Save. If nothing on the screen does it: press Ctrl+S to save.

    # PowerPoint: theme, transition and animation
    words: slide design, slide theme, transition, powerpoint animation, slide animation
    on: 10, 11
    On the Design tab open a theme in the Variants gallery or Themes group to restyle the whole show. Select a slide, open the Transitions tab, choose an effect and adjust Effect Options if needed. For an object or text, select it, open the Animations tab, choose an effect and set Duration or Start. Confirm the slide shows the new design and clicking Preview plays the effect; keep it simple.

    # PowerPoint: play the slideshow
    words: slideshow, present slides, start presentation, presentation play karo
    on: 10, 11
    On the Slide Show tab click From Beginning, or click From Current Slide to start at the slide you are on. Click the mouse to go to the next slide; right-click the slide and choose Next, Previous or End Show. Confirm slides fill the screen and the editor comes back. If nothing on the screen does it: press F5 to start, Shift+F5 from the current slide, N, Space or the Right arrow for the next slide, P or the Left arrow to go back, and Esc to end the show.

    # Notepad: write, find and save a note
    words: notepad, text file, write note, save txt, note banao
    on: 10, 11
    Open Notepad from Start and type. To find words click Edit > Find, and close Find when done. In Windows 11 click View > Word wrap; in Windows 10 click Format > Word Wrap. Choose File > Save, choose a folder and File name, then click Save (or File > Save As for a new copy). Confirm the title shows the file name and the text reopens unchanged. If nothing on the screen does it: press Ctrl+F to find, Esc closes Find, and Ctrl+S saves.

    # Paint: draw, resize and save an image
    words: paint app, open paint, in paint, ms paint, resize image, resize picture, paint kholo
    on: 10, 11
    Open Paint from Start. On the Home tab (Windows 11: right on the toolbar) pick Pencil, Brush, Fill with color, Shapes or Text, choose a colour, then draw on the canvas. Use Select to outline an area and click Crop, or click Resize, Rotate or Flip to change the image. Click the disk Save icon; for a new file use File > Save as and choose PNG or JPEG. Confirm the saved picture opens with your changes. If nothing on the screen does it: press Ctrl+S to save.

    # Calculator: do sums and change mode
    words: calculator, calculator kholo
    on: 10, 11
    Open Calculator from Start. Click the on-screen keys, then click = for the result; click C to clear and backspace to delete a digit. Click the Open navigation button (three lines) to switch modes such as Standard, Scientific, Programmer or Converter. Click History to see earlier sums, or click MC, MR, M+ and M- for memory. Confirm the chosen mode name and result show on screen. If nothing on the screen does it: type with the number keys and press Enter for the result.

    # Photos: view, crop, rotate and save a picture
    words: photos app, crop photo, crop picture, rotate photo, rotate picture, photos kholo
    on: 10, 11
    Double-click an image file to open it in Photos, or search Photos in Start and pick the file. Use the zoom slider to zoom, and click Slideshow to play them. Click Edit, choose Crop & rotate or Crop, drag the frame or use rotate and flip controls, then click Save or Save a copy. Confirm the saved image shows the change; a copy keeps the original. If nothing on the screen does it: press Ctrl+plus and Ctrl+minus to zoom.

    # Steam: open, find a game, install and play
    words: steam, install steam game, install game, game install karo
    on: 10, 11
    Open Steam from Start or the desktop; if it asks to sign in, the owner must do that. Click Library, use the Search box to find the game, and click it. Click Install, pick a drive if asked, then Next and Finish. Watch the Downloads queue at the bottom; when the button becomes Play, click it to launch. Confirm the game's page shows Play instead of Install.

    # Steam: check and start game updates
    words: steam update, update game, download queue, game update karo
    on: 10, 11
    Open Steam and click Downloads at the bottom to open the download manager. If an update is waiting, click Update or Update Now; Steam normally updates games automatically. To set this per game, right-click it in Library > Properties > Updates and choose Automatic updates. Wait until the queue shows the update complete. Confirm the game button says Play and no update is pending.

    # Steam: open settings
    words: steam setting, steam download setting, steam storage
    on: 10, 11
    Open Steam, click the Steam menu at the top left, and choose Settings (or click the gear icon if shown). Use Downloads for download speed, schedule and region, Storage for library folders, and Interface for display and language. Change options on the page and close it with the back arrow or X. Confirm the chosen option stays set when you reopen Settings.

    # Steam: open friends and add someone
    words: steam friend, add friend steam, steam chat
    on: 10, 11
    Open Steam and click Friends & Chat at the lower right corner, or open the Friends & Chat interface. To add someone click the friend plus icon at the top of the friends list and search their name or profile link. Send the request; they appear in the list after accepting. Click a friend's name to open chat and type. Confirm the request shows Pending, or the friend appears Online or Offline.

    # Epic Games: open, find a game, install and launch
    words: epic game, epic launcher, epic library, epic kholo
    on: 10, 11
    Open Epic Games Launcher from Start or the desktop; if it asks to sign in, the owner must do that. Go to Library and find the game with the search or filters (Installed shows only installed titles). Click the game tile, click Install, choose the install folder or default, and confirm Install. Wait for the download to finish; the button changes to Launch. Confirm the game starts from Launch.

    # Epic Games: update a game and check downloads
    words: epic update, epic download, epic update karo
    on: 10, 11
    Open Epic Games Launcher and go to Library. If a game needs an update its button says Update; click it to start. Open Downloads at the bottom left (newer builds: bottom centre) to watch progress or pause. Automatic updates are set for each game: Library > three dots at the game > Manage > Auto Update. Confirm progress finishes and the tile shows Launch.

    # Epic Games: open settings and downloads
    words: epic setting, epic download setting
    on: 10, 11
    Open Epic Games Launcher. Click the settings icon at the top right next to your profile and choose Settings; in newer builds click the Epic Games icon at the top left and choose Settings. Downloads there has the install location, the speed limits and Scheduled downloads. Automatic updates are set at each game in the Library instead. Change what you need and close the panel. Confirm the setting remains when you reopen Settings.

    # Epic Games: open friends and add someone
    words: epic friend, epic chat
    on: 10, 11
    Open Epic Games Launcher. Click the icon with two silhouettes at the top right to open the Friends list; in newer builds use the social panel on the right. Click the silhouette with the plus sign (Add Friend) to open Add friends. Enter the player's Epic display name or search, send the request, and accept requests in the same list. Confirm the request is pending or the friend appears in the list.

    # Set a game to use high performance graphics in Windows 11
    words: graphics setting, gpu preference, use graphics card, game lag
    on: 11
    Open Settings > System > Display > Graphics (open_setting "display-advancedgraphics"). Under Custom options for apps select the game, or click Add desktop app and Browse to its .exe. Click the game to unfold it and pick High performance under GPU preference; it counts at once. Older builds: click Options, choose High performance and click Save. Close and reopen the game. Confirm it still runs and, if listed, shows the chosen preference.

    # Set a game to use high performance graphics in Windows 10
    words: graphics setting, gpu preference, use graphics card, game lag
    on: 10
    Open Settings > System > Display > Graphics settings (open_setting "display-advancedgraphics"). Under Choose an app to set preference choose Desktop app or Microsoft Store app, then Browse for the game's .exe or select the app. Click Add, select the game, click Options, choose High performance, and click Save. Close and reopen the game. Confirm the game runs and the preference stays High performance.

    # No sound: check volume and output
    words: no sound, no audio, sound not working, audio not working, hear nothing, can't hear, sound problem, awaaz nahi
    on: 10, 11
    Check the speaker icon is not muted and the volume slider is up; click the speaker icon to unmute. Use open_setting "sound" and choose the correct device under Output, such as speakers or headphones. In open_setting "apps-volume" or Volume mixer raise System and the app's slider. It worked when the meter moves while something plays. If it does and the owner hears nothing, the sound of the stream on the owner's side is off: say so.

    # No internet: check Wi-Fi and airplane mode
    words: no internet, internet not working, internet problem, airplane mode, network adapter, net nahi chal raha
    on: 10, 11
    Never switch off the network, Wi-Fi or the adapter of this PC, and never turn Airplane mode on: the stream would end and nobody could switch it back on. If a page does not load, try another one first. Settings > Network & internet shows at the top (Windows 10: under Status) whether the PC is connected. Look whether a proxy is on (open_setting "network-proxy"). Tell the owner what you see before changing anything.

    # An app hangs or freezes
    words: not responding, app hangs, app frozen, app stuck, app atak gaya
    on: 10, 11
    Wait a moment: a busy app may recover by itself, so do not click repeatedly. If it stays frozen or says Not responding, right-click Start > Task Manager, select the app on Processes and click End task (or right-click > End task). Unsaved work in that app is lost. Reopen the app and save often. Confirm the window closes and a fresh window opens normally. If nothing on the screen does it: press Ctrl+Shift+Esc to open Task Manager.

    # The PC is running slow
    words: slow pc, pc slow, computer slow, running slow, so slow, pc slow hai
    on: 10, 11
    Right-click Start > Task Manager (a small list without tabs: click More details) and look at Processes; click the heading CPU, Memory or Disk to sort by it. Tell the owner which apps use the most and end one only if they want that. Never end a process you do not know. On the Startup tab apps can be stopped from starting with Windows. It worked when the numbers at the top of the columns fall. If nothing on the screen does it: press Ctrl+Shift+Esc to open Task Manager.

    # The disk is full or low on space
    words: disk full, low disk, storage full, disk space, uses space, disk bhar gaya
    on: 10, 11
    Use open_setting "storagesense", or Settings > System > Storage, to see what uses the space. Games are usually the biggest: Settings > Apps lists them, sort by Size. Temporary files there can be ticked and removed, but leave Downloads unticked: it empties the owner's whole Downloads folder. Tell the owner what is big and ask before removing anything. It worked when This PC in File Explorer shows more free space.

    # Apps look blurry
    words: blurry, fuzzy text, dhundhla
    on: 10, 11
    Open Settings > System > Display and set Scale and Display resolution to Recommended. On Windows 10 open Advanced scaling settings and turn on Let Windows try to fix apps so they're not blurry. For one app, right-click its shortcut or .exe > Properties > Compatibility > Change high DPI settings, tick Override high DPI scaling behavior and choose Application, then click OK and reopen the app. Check its text is sharp.

    # Hidden icons beside the clock
    words: tray icon, hidden icon, system tray, icon beside clock
    on: 10, 11
    Some programs run only as a small icon at the bottom right. Click the small Up arrow left of the clock to see the hidden ones. A left click or double-click opens the program, a right click shows its menu, often with Settings and Exit or Quit. Closing the window of such a program with X usually leaves it running there.

    # Open system tools quickly
    words: device manager, disk management, event viewer, computer management, system tools
    on: 10, 11
    Right-click the Start button: the menu has Device Manager, Disk Management, Event Viewer, Task Manager, Settings, File Explorer, Run and Shut down or sign out. This works where a shortcut with the Windows key can't be sent. Only look in these tools; ask the owner before changing anything.

    # Run a command or open a system folder by name
    words: run dialog, run box, appdata, startup folder, temp folder, control panel
    on: 10, 11
    Right-click Start > Run, type a name and click OK: control for the old Control Panel, %appdata% or %localappdata% for app data, %temp% for temporary files, shell:startup for the folder of programs that start with Windows, dxdiag for graphics facts, msinfo32 for system facts. Or click the empty part of File Explorer's address bar, type the name and click the Go arrow. If nothing on the screen does it: press Enter.

    # See what hardware the PC has
    words: which graphics card, which gpu, how much ram, which processor, which cpu, pc specs, system info
    on: 10, 11
    open_setting "about" shows processor, memory and the Windows version. For the graphics card right-click Start > Task Manager (a small list without tabs: click More details), open the Performance tab and click GPU: the name stands at the top right, its memory below. The same tab shows how much of the processor, memory and disk is in use right now. If nothing on the screen does it: press Ctrl+Shift+Esc to open Task Manager.

    # Work with a file dialog
    words: save dialog, open dialog, file dialog, save in folder, upload file, choose file
    on: 10, 11
    In a Save or Open window click the File name box and type the full path, such as C:\Users\Public\Documents\note.txt, then click Save or Open. A folder path alone opens that folder. The list on the left has Desktop, Documents and Downloads. If a file is missing in the list, look at the file type box beside or below File name: choose All files. If nothing on the screen does it: press Enter after the path.

    # Move through File Explorer quickly
    words: folder up, go back folder, large icons, preview pane, explorer view
    on: 10, 11
    Click Up or Back at the address bar to go a folder up or back, and Refresh to load the list again. View tab: Large icons or Details, and Preview pane. Right-click a folder's taskbar icon and click Open new window. If nothing on the screen does it: Alt+Up one folder up, Alt+Left back, F5 reload, Alt+P preview, Ctrl+N a second window, Ctrl+Shift+2 large icons, Ctrl+Shift+6 details; typing a name's first letters jumps to it.

    # Rename many files in a row
    words: rename all, rename several, rename many, rename multiple
    on: 10, 11
    Use rename_file for each file. To give all the same name with numbers, select them all, right-click one, choose Rename and type the name; click empty space. If nothing on the screen does it: press F2, type the name and press Tab instead of Enter, so the next file is ready; press Enter instead makes name (1), name (2) and so on; Ctrl+Z takes it back.

    # Copy the path of a file or folder
    words: file path, copy path, folder path, full path
    on: 10, 11
    On Windows 11 right-click the file and choose Copy as path; the path is then ready to paste, in quotation marks. For a folder that is open, click the empty part of the address bar at the top: the whole path appears selected, then right-click and choose Copy. If nothing on the screen does it: on Windows 10 hold Shift and right-click the file and choose Copy as path; Ctrl+C copies the selected address and Ctrl+V pastes the path.

    # Fill in a form with fill, pick and tick
    words: fill form, fill in, registration form, text field, dropdown, drop-down
    on: 10, 11
    Click the first field and use fill to replace its whole content with exactly the words; use pick to choose an entry in a drop-down or list; use tick for a check box, switch or radio button, on or off. Look at the filled form before sending it: a list or a date field may have changed what was typed. If nothing on the screen does it: press Tab for the next field, Shift+Tab goes back, Space ticks a box, arrow keys pick from a list and Enter confirms.

    # Set a slider exactly
    words: slider, exact value, exactly percent
    on: 10, 11
    Use slide with the slider and a percent to set it. Or drag the slider near the value first. The number beside it shows the value; some sliders show it only while they are being moved. If nothing on the screen does it: use the arrow keys while it is still selected; each press moves it one small step, Page Up and Page Down move it by more, Home and End go to the ends.

    # Browser addresses for hidden pages
    words: chrome settings, edge settings, brave settings, browser extension, browser setting, clear cache, clear cookies
    on: 10, 11
    Open Settings, Extensions, Downloads or History from the browser's menu or its side menu. Edge and Brave have the same entries. Ask the owner before clearing history, cookies and cache, since it signs them out of websites. If nothing on the screen does it: type chrome://settings, chrome://extensions, chrome://downloads or chrome://history in the address bar (Edge uses edge://, Brave brave://); Ctrl+Shift+Delete opens the clear window, and Ctrl+Shift+R loads a page fresh.

    # Browser tricks with links and tabs
    words: open link new tab, link in new tab, move tab, duplicate tab, many tabs, mute tab, pin tab
    on: 10, 11
    A middle click on a link opens it in a new tab behind this one. A right click on a tab offers Duplicate, Pin and Mute site. Dragging a tab out of the strip makes it a window of its own. If nothing on the screen does it: Ctrl and a click opens a link in a new tab, Ctrl+1 to Ctrl+8 jump to that tab and Ctrl+9 to the last one; Shift+Esc in Chrome shows which tab uses much memory.

    # Get rid of pop-ups on a website
    words: cookie banner, cookie popup, popup, pop-up, close ad, overlay
    on: 10, 11
    Look for a small X in a corner of the box to click, or words such as Not now, No thanks, Skip or Close. For cookies choose Reject all or Only necessary; it may hide behind Manage or Settings. Do not click the big coloured button without reading it: it often accepts or signs up. If nothing on the screen does it: press "escape" first.

    # YouTube with the keyboard
    words: youtube, youtube video
    on: 10, 11
    Click the video once; use the player's play and pause, next, captions, speaker and full screen buttons. Quality is behind the gear at the bottom right. Skip appears on an ad after a few seconds. If nothing on the screen does it: K plays or stops, J and L go 10 seconds back and on, F fills the screen, M mutes, C shows captions, 0 to 9 jump to that tenth of the video, Shift+N plays the next one, > or < with Shift change the speed, and the slash key goes to the search box.

    # Video players
    words: vlc, media player, movie, subtitle
    on: 10, 11
    Move the mouse over the picture to show the controls: click play or pause, the full screen button, the timeline, the volume slider and the subtitle or sound track menu. If nothing on the screen does it: Space plays and stops, F or F11 fills the screen, Esc leaves it, arrow keys jump; in VLC Shift+Left or Shift+Right jumps a few seconds, Alt with them 10 seconds, Ctrl a minute; V changes subtitles, B sound track, Ctrl+Up and Ctrl+Down volume, + and - speed.

    # Move and select in long texts and tables
    words: end of document, start of document, last row, long document, long list
    on: 10, 11
    Drag the scroll bar to the start or end, and drag over text or cells to select them. If nothing on the screen does it: Ctrl+Home goes to the start, Ctrl+End to the end, Ctrl with the left or right arrow jumps word by word, Shift selects the text between; in Excel Ctrl with an arrow jumps to the end of the filled cells and Ctrl+Shift with an arrow selects up to there; the Name box left of the formula bar takes a cell such as B250 and jumps to it.

    # Excel tricks
    words: excel fill down, fill series, copy formula, excel date, delete duplicates, remove duplicates, excel cell
    on: 10, 11
    Double-click the small square at the bottom right of a cell to fill its formula or series down beside the data. Data > Remove Duplicates removes double rows. Click a cell and edit in the formula bar. If nothing on the screen does it: F2 edits a cell, F4 adds the $ signs in a formula, Ctrl+; writes today's date, Alt+Enter makes a new line in a cell, Ctrl+Shift+L switches the filter on, and Ctrl+Z takes Remove Duplicates back.

    # Word and text tricks
    words: page break, change case, clear formatting, paste without formatting, capital letters
    on: 10, 11
    Right-click where text goes and choose Keep text only to paste it without its old look. In Word, Layout > Breaks > Page starts a new page; on Home use Change Case, Clear All Formatting and the line spacing button. If nothing on the screen does it: in Word Ctrl+Enter starts a new page, Shift+F3 changes case, Ctrl+Space removes formatting, Ctrl+1 and Ctrl+2 set line spacing; Ctrl+Shift+V pastes without formatting in browsers and newer Word.

    # Steam tricks
    words: launch option, verify game files, game files, steam overlay, fps counter, game folder, screenshot folder steam
    on: 10, 11
    In the Library right-click a game: Properties > General has the launch options, Installed Files has Verify integrity of game files (repairs a broken game) and Browse (opens its folder). Steam > Settings > In Game has the overlay and the Performance Monitor (frames per second). If nothing on the screen does it: Shift+Tab opens the overlay inside a game.

    # Leave a game or a full screen program
    words: quit game, exit game, close game, leave game
    on: 10, 11
    Use close to close the game, or click it and choose Quit or Exit to desktop. Save first if the game doesn't. A game that stops reacting can be ended in Task Manager (right-click Start > Task Manager), losing progress since last save. If nothing on the screen does it: press Esc and choose Quit or Exit to desktop; with no menu Alt+Tab leaves it running, Alt+F4 asks many games to close, and Ctrl+Shift+Esc opens Task Manager. If "Shut Down Windows" appears, press Esc, never OK.

    # Discord basics
    words: discord
    on: 10, 11
    Servers are the round pictures on the far left, channels the list beside them, friends and messages behind the Discord sign at the top. The microphone and headphones signs at the bottom left mute; the gear beside them opens the settings, where Voice & Video chooses the devices. Click the send button to send. If nothing on the screen does it: Ctrl+K jumps to any person, server or channel by name, Enter sends a message at once and Shift+Enter makes a new line.

    # Spotify basics
    words: spotify, play song, play music, playlist
    on: 10, 11
    Click the search box and type to find songs. Double-click a song in a list to play it, or click the round green play and pause, next and previous buttons; they are in the bar at the bottom, which also shows what is playing. A right click on a song offers Add to playlist and Add to queue. If nothing on the screen does it: Ctrl+K jumps to the search box, and Space plays and stops.

    # Something can't be clicked or typed
    words: can't click, can't type, button gray, greyed out, nothing happens
    on: 10, 11
    A small window may be open behind or beside it and wait for an answer: look for one, also as a blinking icon on the taskbar. A grey button often waits for a field to be filled or a box to be ticked; scroll the text or form to its end. A click may first only bring the window to the front, so click again. A program that is run as administrator may ignore the mouse: tell the owner.

    # Make desktop icons bigger, smaller or hide them
    words: desktop icons, icon size, hide icons, big icons, icons gayab, icon bada karo
    on: 10, 11
    Right-click an empty part of the desktop, point at View and choose Large icons, Medium icons or Small icons. If all icons are gone, click View > Show desktop icons so that it has a tick; the same click hides them again. Nothing is deleted when they are hidden. It worked when the icons have the new size or are back. If nothing on the screen does it: hold Ctrl and turn the mouse wheel on the desktop for sizes in between.

    # Put This PC and other system icons on the desktop
    words: this pc icon, my computer icon, recycle bin missing, recycle bin icon, my computer desktop par
    on: 10, 11
    Open Settings > Personalization > Themes (open_setting "themes") and click Desktop icon settings. A small window opens: tick Computer for This PC, and User's Files, Network, Recycle Bin or Control Panel as wanted. Click OK. To take one away, remove its tick. It worked when the icon stands on the desktop; if it does not show, right-click the desktop and check that View > Show desktop icons has a tick.

    # Make a desktop shortcut
    words: desktop shortcut, create shortcut, shortcut to app, shortcut to folder, shortcut banao
    on: 10, 11
    For a file or folder: right-click it, on Windows 11 choose Show more options, then Send to > Desktop (create shortcut). For an app: open Start, find it in the list of all apps and drag it onto the desktop. For a path: right-click the empty desktop, choose New > Shortcut, type or browse to the path, click Next, give a name and click Finish. A shortcut has a small arrow on its picture; deleting it does not delete the file or app.

    # Pin an app to the taskbar or take it off
    words: pin to taskbar, unpin, add to taskbar, taskbar icon, taskbar me lagao
    on: 10, 11
    Click Start, type the name of the app, right-click the result and choose Pin to taskbar. If the app is already open, right-click its icon on the taskbar and choose Pin to taskbar there. To take it off, right-click the icon on the taskbar and choose Unpin from taskbar; the app itself stays installed. Drag an icon left or right to change the order. It worked when the icon stays after the app is closed.

    # Taskbar buttons, labels and position in Windows 10
    words: small taskbar, taskbar labels, combine taskbar, taskbar on top, taskbar position, move taskbar
    on: 10
    Right-click an empty part of the taskbar and choose Taskbar settings (open_setting "taskbar"). Turn on Use small taskbar buttons for a thinner bar. Under Combine taskbar buttons choose Always, hide labels, or When taskbar is full, or Never to see the names. Under Taskbar location on screen choose Bottom, Left, Top or Right. Each choice counts at once. Tell the owner if you move the taskbar, since Start moves with it.

    # Remove the weather or search box from the Windows 10 taskbar
    words: weather taskbar, news and interests, search box taskbar, hide search box, taskbar search, mausam hatao
    on: 10
    For the weather: right-click an empty part of the taskbar, choose Taskbar settings, scroll to News and interests and turn Show news and interests on the taskbar Off. For the search box: right-click the taskbar, point at Search and choose Hidden, or Show search icon only to keep a small icon. Show search box brings it back. Show Task View button in the same menu shows or hides that button. It worked when the space on the taskbar is free.

    # Show seconds in the clock in Windows 11
    words: clock seconds, seconds in clock, show seconds, ghadi me second
    on: 11
    Right-click the clock at the right end of the taskbar and choose Adjust date and time (open_setting "dateandtime"). Unfold Show time and date in the System tray with the small arrow and tick Show seconds in system tray clock. Windows warns that it uses more power, which matters little on a desktop PC. Untick it to go back. It worked when the clock on the taskbar counts the seconds.

    # Tricks with taskbar icons
    words: second window, open another window, new window of same app, switch windows same app, dusri window
    on: 10, 11
    Click a taskbar icon to open or switch to its window. A plain right-click shows recent files. If one icon stands for several windows, point at it and click the preview you want. If nothing on the screen does it: hold Shift and click a taskbar icon for a second window, hold Ctrl and click it again and again for its next windows, hold Shift and right-click it for the window menu (Restore, Move, Size, Minimize, Maximize, Close), which also helps a window that is off the screen.

    # Let the desktop background change by itself
    words: slideshow background, changing wallpaper, rotate wallpaper, next background, wallpaper apne aap badle
    on: 10, 11
    Right-click the empty desktop and choose Personalize > Background (open_setting "personalization-background"). Under Personalize your background choose Slideshow and browse to the folder with the pictures. Set how often the picture changes and turn shuffle on or off. To skip a picture, right-click the desktop and choose Next desktop background. A slideshow does not work together with several virtual desktops. It worked when the picture changes.

    # Make two snapped windows wider or narrower together
    words: resize split screen, split screen size, divider between windows, one third, dono window size
    on: 10, 11
    First snap both windows side by side. Move the pointer slowly to the line between them until it turns into a double arrow and a bar appears. Drag the bar left or right: one window grows and the other shrinks, with no gap. If only one window changes, open Settings > System > Multitasking (open_setting "multitasking") and check that Snap windows is On. It worked when both windows still touch and fill the screen.

    # Keep notifications on the screen longer
    words: notification time, notification too fast, notification disappears, notification longer, notification der tak
    on: 10, 11
    Windows 10: open Settings > Ease of Access > Display and pick a time under Show notifications for, from 5 seconds up to 5 minutes. Windows 11: open Settings > Accessibility > Visual effects and pick a time under Dismiss notifications after this amount of time. The next banner then stays that long at the bottom right. Notifications that are gone still wait in the notification center beside the clock. Confirm the dropdown shows the new time.

    # Turn off animations and see-through effects
    words: animation off, transparency off, visual effects, windows faster look, animation band karo
    on: 10, 11
    Windows 10: open Settings > Ease of Access > Display and turn Show animations in Windows and Show transparency in Windows Off. Windows 11: open Settings > Accessibility > Visual effects and turn Animation effects and Transparency effects Off. The same page has the scroll bars: Automatically hide scroll bars in Windows Off (Windows 10) or Always show scrollbars On (Windows 11). Menus and windows then open at once, without sliding or fading.

    # Change mouse speed and scrolling
    words: mouse speed, pointer speed, cursor speed, mouse too slow, mouse too fast, scroll speed, mouse tez karo
    on: 10, 11
    Use open_setting "mousetouchpad". Windows 10 (Settings > Devices > Mouse): drag Cursor speed, and set Choose how many lines to scroll each time. Windows 11 (Settings > Bluetooth & devices > Mouse): drag Mouse pointer speed and Lines to scroll at a time. Never change the primary button from Left to Right: every later click would then be the wrong one. Move in small steps and ask the owner how it feels.

    # Find the mouse pointer with the Ctrl key
    words: find pointer, lost pointer, lost cursor, where is the mouse, mouse gayab, circle around mouse
    on: 10, 11
    Use open_setting "mousetouchpad". Click Additional mouse options (Windows 11: Additional mouse settings). In the window Mouse Properties open the tab Pointer Options and tick Show location of pointer when I press the CTRL key, then click OK. The same tab can hide the pointer while typing or draw a trail behind it. If nothing on the screen does it: from then on, pressing and letting go of Ctrl draws a circle around the pointer; test it once with Ctrl.

    # Open the on-screen keyboard
    words: on-screen keyboard, screen keyboard, virtual keyboard, keyboard broken, key not working, screen wala keyboard
    on: 10, 11
    Windows 10: open Settings > Ease of Access > Keyboard (open_setting "easeofaccess-keyboard") and turn Use the On-Screen Keyboard On. Windows 11: open Settings > Accessibility > Keyboard and turn On-screen keyboard On. A keyboard window appears; click its keys to type into the window that was used last. Drag it by its title bar if it covers something. Close it with its X or turn the same switch Off.

    # Set a timer or an alarm
    words: timer, alarm, remind me in, countdown, wake me, alarm lagao, timer lagao
    on: 10, 11
    Click Start, type Clock and open it (older Windows 10: Alarms & Clock). Choose Timer or Alarm on the left. Click the + button to make a new one, set the time and a name, and save it. Start a timer with its play button; an alarm needs its switch On. It also rings when the app is closed, but not reliably while the PC sleeps. When it rings, Snooze repeats it later and Dismiss ends it. Confirm the time left is counting or the switch is On.

    # Keep Calculator on top and convert units
    words: calculator on top, convert currency, convert units, kg to pounds, cm to inch, date calculation, dollar to rupee
    on: 10, 11
    Open Calculator in Standard and click the small Keep on top icon beside the word Standard. It then stays in front of all others; click the icon again to bring it back. For converting click the button with three lines and choose Currency, Length, Volume, Temperature or another unit, pick the two units and type the number. Date calculation in the same menu counts the days between two dates. If nothing on the screen does it: Alt+Up keeps it on top and Alt+Down brings it back.

    # Sticky Notes on the desktop
    words: sticky note, note on desktop, yellow note, quick note, desktop note, note chipkao
    on: 10, 11
    Click Start, type Sticky Notes and open it. Signing in is not needed; the owner can skip it. Click the + icon for a new note and type; it saves by itself. The three dots on a note change its colour or delete it. The notes list has a search box. Closing a note with X only hides it: double-click it in the list to bring it back. It worked when the note stands in the list. If nothing on the screen does it: press Ctrl+N for a new note and Ctrl+F to search.

    # See what is waiting at the printer
    words: print queue, printer stuck, print job, printer not printing, print nahi ho raha
    on: 10, 11
    Windows 10: open Settings > Devices > Printers & scanners (open_setting "printers"), click the printer, then Open queue. Windows 11: open Settings > Bluetooth & devices > Printers & scanners, click the printer, then Open print queue. A window lists the waiting documents with their state and pages. If a document is stuck, tell the owner its name and state before removing it. An empty list means that nothing is waiting.

    # Remove a USB stick or drive safely
    words: eject usb, safely remove, remove usb, pendrive nikalo, usb stick, external drive
    on: 10, 11
    Close all files and windows of the drive first. Click the small Up arrow (Show hidden icons) beside the clock, then the USB icon Safely Remove Hardware and Eject Media, and choose Eject for the right drive. Check the name well: do not eject a network, sound or keyboard device. Wait for the message Safe To Remove Hardware, then the owner can pull it out. If Windows says it is still in use, close the program that uses it.

    # Make an app start with Windows
    words: add to startup, start automatically, open at startup, apne aap khule
    on: 10, 11
    First look in Settings > Apps > Startup (open_setting "startupapps"): if the app is listed, turn it On. If not, right-click Start > Run, type shell:appsfolder and click OK; repeat for shell:startup. Drag the app from the first window into the second. To undo it, delete only the shortcut in the startup folder. It counts from the next sign-in. If nothing on the screen does it: press Enter after typing.

    # Take a screenshot with a delay
    words: screenshot delay, screenshot of menu, screenshot timer, screenshot with countdown, delay snip
    on: 10, 11
    This catches menus that close as soon as you click elsewhere. Open Snipping Tool from Start. Windows 10: click Delay, choose 1 to 5 seconds, then click Mode and pick the kind of snip; the countdown starts. Windows 11: choose the seconds in the delay menu with the clock sign, then click New. Open the menu before the time is over. When the screen dims, drag over the area. It worked when the open menu is in the picture.

    # Copy text out of a picture in Windows 11
    words: text from picture, text from image, ocr text, copy text from screenshot, photo se text, extract text
    on: 11
    Open Snipping Tool from Start, click New and drag over the text. In the Snipping Tool window click Text actions in the toolbar; the text it finds is marked. Click Copy all text, or select a part with the mouse and click Copy. Paste it into Notepad by right-clicking and compare it with the picture, since single letters and digits can be wrong. If Text actions is missing, update Snipping Tool from Microsoft Store. If nothing on the screen does it: press Ctrl+C and Ctrl+V.

    # Pin a folder to Quick access
    words: quick access, pin folder, favourite folder, folder in left pane, folder pin karo
    on: 10, 11
    In File Explorer right-click the folder and choose Pin to Quick access. It then stands at the top of the left pane in every window, with a small pin sign. To take it away, right-click it there and choose Unpin from Quick access; the folder and its files stay where they are. On Windows 11 the pinned folders also show on the page Home. It worked when one click in the left pane opens the folder.

    # Open File Explorer on This PC
    words: explorer opens quick access, explorer start page, open this pc first, explorer home
    on: 10, 11
    Open File Explorer. Windows 10: click View at the top, then Options at the right end. Windows 11: click See more (three dots) in the bar at the top, then Options. The window Folder Options opens on the tab General. In the list Open File Explorer to choose This PC and click OK. To go back choose Quick access (Windows 11: Home). Close File Explorer and open it again: it worked when it shows the drives.

    # Tick boxes for choosing files
    words: file checkbox, check boxes, tick files, select files without ctrl, tick box files
    on: 10, 11
    Windows 10: in File Explorer click View > Options > Change folder and search options, open the tab View, tick Use check boxes to select items and click OK. Windows 11: click View > Show > Item check boxes. A small box then appears on a file when the pointer is over it. Ticking boxes chooses several files with no Ctrl key held, which is safer over a slow connection. It worked when ticked files stay marked.

    # Hide recent files in File Explorer
    words: recent files, hide recent files, clear recent files, privacy explorer, recent files hatao
    on: 10, 11
    Open File Explorer. Windows 10: click View > Options. Windows 11: click See more (three dots) > Options. On the tab General look at Privacy at the bottom: remove the ticks for recently used files and frequently used folders. Click Clear to empty the present list, then OK. The files themselves are not deleted, only the list. It worked when Quick access or Home no longer shows recent files.

    # Tabs in File Explorer in Windows 11
    words: explorer tab, file explorer tabs, folder in new tab, two folders one window
    on: 11
    In Explorer click + beside the tab for a new tab, and its X to close it; the last tab closes the window. To copy between tabs, select the files, right-click > Copy, then right-click the other tab > Paste. Windows 11 needs 22H2 or newer; Windows 10 has no tabs: right-click the folder's taskbar icon and click Open new window. Both folders show as tabs. If nothing on the screen does it: Ctrl+T opens a new tab, Ctrl+W closes it, Ctrl+C and Ctrl+V copy, Ctrl+N a second window.

    # Search files by date, size or kind
    words: find big files, find large files, search by date, find photos, files from today, badi file dhoondo
    on: 10, 11
    Open the folder or drive in Explorer, click the search box and type a filter; results appear as you type. Examples: kind:pics for pictures, kind:docs for documents, date:today, date:last week, ext:.pdf for one file type. Two filters with a space must both fit, such as kind:pics date:today. Capital OR and NOT work, and quotation marks look for exact words. If nothing shows, check the spelling: there is no space after the colon. If nothing on the screen does it: press Enter.

    # Open a file with another program
    words: open file with, open in another app, always open with, wrong program opens, dusre app me kholo
    on: 10, 11
    Right-click the file, point at Open with and pick the program. If it is not there, click Choose another app and look under More apps. For one time only, leave the box Always use this app unticked and click OK (Windows 11: Just once). To make it lasting for this kind of file, tick the box or click Always; ask the owner first, since it changes all files of that kind. It worked when the file opens in the chosen program.

    # Drag files with Ctrl or Alt
    words: drag file, drag and drop copy, copy by dragging, drag shortcut, file properties shortcut
    on: 10, 11
    Use move_file to move a file to another folder. By mouse: dragging a file to another place on the same drive moves it. Keep the mouse button down until the target folder is marked. If nothing on the screen does it: hold Ctrl while letting go to copy (a plus shows at the pointer), hold Alt while letting go for a shortcut, Alt+Enter opens Properties, Ctrl with the wheel changes icon size, and Ctrl+Z undoes a wrong drop.

    # Chrome: group tabs and find an open tab
    words: tab group, group tabs, search tabs, too many tabs, find open tab, tabs group karo
    on: 10, 11
    Right-click a tab and choose Add tab to group > New group, then type a name and pick a colour. Drag other tabs into the group. A click on the group's name folds it together or opens it again. To take a tab out, right-click it and choose Remove from group. It worked when the tabs stand together under one colour. If nothing on the screen does it: press Ctrl+Shift+A to open Tab Search, type a part of the page's name and press Enter to jump to that tab.

    # Chrome: watch a video in a small window
    words: picture in picture, small video window, video on top, floating video, video chhota window
    on: 10, 11
    Start the video on its web page. Click the Media control icon (a note with lines) at the top right of Chrome, then Enter picture-in-picture on the video there. A small window stays in front of all others; drag it to a free corner and pull at its edge to change the size. The same media panel plays and stops sound from any tab. Close the small window with its X. If the icon is missing, no tab is playing anything.

    # Chrome: choose where downloads are saved
    words: download folder, download location, change download folder, ask where to save, download kaha jata hai
    on: 10, 11
    Click the three dots at the top right > Settings > Downloads, or type chrome://settings/downloads in the address bar. Beside Location click Change and pick a folder. Turn on Ask where to save each file before downloading if the owner wants to choose every time. Files that were downloaded before stay in the old folder. It worked when the new folder stands under Location and the next download lands there.

    # Chrome: save a web page or a picture from it
    words: save web page, save image, save picture from website, download picture, photo save karo
    on: 10, 11
    For a picture: right-click it and choose Save Image As, pick the folder and click Save. For the whole page: click the three dots > More Tools > Save Page As. If a right-click on a picture shows no Save Image As, the page puts something over it: click the picture first to open it large, then try again. Tell the owner the name and folder of the file. It worked when the file opens from there. If nothing on the screen does it: press Ctrl+S to save the page.

    # Chrome: home button and pages at start
    words: homepage, home button, startup page, open last tabs, continue where i left off, chrome start page
    on: 10, 11
    Click the three dots > Settings. For the pages at start open On startup and choose Open the New Tab page, Continue where you left off, or Open a specific page or set of pages, then Add a new page. For the small house beside the address bar open Appearance and turn Show Home button On, then type the address wanted. To test it, close all Chrome windows and open Chrome again, but ask first if tabs are open.

    # Chrome: translate a page
    words: translate page, translate website, page in english, page in hindi, translate karo, language of page
    on: 10, 11
    Open the page. Click the Translate icon at the right end of the address bar and choose the language, or right-click an empty part of the page and choose Translate to with the language named there. The same icon switches back to the original text. If no offer appears, open the three dots > Settings > Languages and turn Use Google Translate On, then reload the page. It worked when the text of the page is in the chosen language.

    # Chrome: put a website on the desktop
    words: website shortcut, website on desktop, website as app, site icon desktop, website ka shortcut
    on: 10, 11
    Open the website. Click the three dots at the top right > Cast, save, and share > Create shortcut. Give it a name and click Create. An icon with the sign of the website appears on the desktop, and a double-click opens the page. To remove it, use delete_file on the icon; nothing else is lost. Do not choose Install page as app unless the owner wants that. It worked when the icon opens the right page.

    # Edge: reading mode and read aloud
    words: read aloud, edge reading mode, read page to me, page without ads, immersive reader, padh ke sunao
    on: 10, 11
    In Edge open an article and click the Reading mode icon in the address bar if present: only the text and its pictures remain. Click it again to go back. Click the three dots > More tools > Read aloud; a bar at the top has play, next paragraph and Voice options for voice and speed, and its X ends it. If nothing on the screen does it: press F9 for Reading mode and F9 again to go back, or Ctrl+Shift+U for Read aloud; F9 does nothing on a shop or start page.

    # Edge: screenshot of a whole web page
    words: full page screenshot, long screenshot, scrolling screenshot, web capture, whole page picture, poora page screenshot
    on: 10, 11
    In Edge open the page and right-click an empty part and choose Screenshot. Drag over one part of the page, or choose the full page for everything down to its end, even what is not on the screen. The picture then opens with tools to draw on it, copy it and save it. Scroll once to the end of a long page first, so that all its pictures are loaded. It worked when the saved picture shows the page to the bottom. If nothing on the screen does it: press Ctrl+Shift+S.

    # YouTube: picture quality and speed
    words: youtube quality, blurry video, 1080p, 4k, youtube speed, faster video, slow video, video saaf karo
    on: 10, 11
    Move the mouse over the video and click the gear at the bottom right. Quality lists what this video offers, such as 1080p or 720p: a higher number is sharper but loads more data, and Auto lets YouTube choose. The same gear has Speed (Playback speed): Normal is the usual one, 1.5 is faster, 0.5 slower. If a high number is missing, YouTube does not offer it for this video. It worked when the gear menu shows the chosen value.

    # Steam: limit download speed and set update times
    words: steam slow download, steam download speed, limit steam, steam update time, steam bandwidth, steam download dheema
    on: 10, 11
    Open Steam > Settings > Downloads. Set a limit for the download speed if downloads disturb other things, or take the limit off if Steam is slow. Only auto-update games lets the owner choose the hours for updates. In Downloads, at the bottom of the Steam window, waiting games can be dragged into another order or paused. This changes only Steam, not the network of the PC. Confirm the speed in the Downloads page changes.

    # Steam: move a game to another drive
    words: move steam game, steam other drive, move game drive, game dusri drive me, steam library folder
    on: 10, 11
    Close the game. In the Steam Library right-click it and choose Properties > Installed Files > Move Install Folder, pick the other drive and click Move. A bar shows the progress; leave Steam open until it is done. The other drive must already be set up as a Steam library and have enough free space. Never move the game's folder by hand in File Explorer. It worked when Installed Files names the new drive and Play still starts the game.

    # Steam: add a game that is not from Steam
    words: non-steam game, add game to steam, other game in steam, epic game in steam
    on: 10, 11
    In Steam click the menu Games at the top left and choose Add a Non-Steam Game to My Library. Tick the program in the list, or click Browse and pick its .exe file, then click Add Selected Programs. It appears in the Library and starts from there, often with the Steam overlay. Steam does not install or update it. To take it out again, right-click it and look under Manage for the entry that removes it from the Library; the program itself stays on the PC.

    # Steam: record gameplay and take screenshots
    words: steam recording, steam clip, record gameplay, game screenshot, steam screenshot, game record karo
    on: 10, 11
    For video open Steam > Settings > Game Recording and choose Record in Background or Record on Demand. View > Recordings & Screenshots in the main window shows all of them. There mark a part with Clip and choose Save/Share > Export Video File to get an mp4. Recording fills the drive, so watch the limit on the same settings page. If nothing on the screen does it: F12 in a game takes a screenshot; it needs the overlay, which is under Steam > Settings > In Game.

    # Epic Games: repair a game that does not start
    words: epic verify, epic repair, epic game not starting, epic game crash, epic game thik karo
    on: 10, 11
    Close the game. In the Epic Games Launcher open Library, click the three dots at the game and choose Manage, then click Verify. The launcher compares all files and loads again only what is broken or missing; a big game takes a while. Do not close the launcher meanwhile. When it is done the button says Launch again. If the game still fails, tell the owner the exact error text before trying anything else.

    # Battle.net: update or repair a game
    words: battle.net, blizzard game, scan and repair, battlenet update, overwatch not starting, diablo repair
    on: 10, 11
    Open the Battle.net app and click the icon of the game at the top. Click the cogwheel beside the button Play. Check for Updates looks for a new version. Scan and Repair followed by Begin Scan checks the files and loads broken ones again. Close the game first and leave the app open until the bar is full. It worked when the big button says Play again.

    # EA app: repair a game
    words: ea app, ea game repair, origin game, fifa not starting, ea fc, sims not starting
    on: 10, 11
    Open the EA app and click Library on the left. Find the game, click the three dots on its tile and choose Repair. The progress shows at the bottom left. The app checks the files and loads again only what is missing. Leave the app open until it is done, then start the game with Play. The old program Origin was replaced by the EA app, so do not look for Origin. It worked when the game starts without the old error.

    # Ubisoft Connect: check game files
    words: ubisoft connect, uplay game, ubisoft verify, assassins creed not starting, ubisoft repair
    on: 10, 11
    Open Ubisoft Connect and click Library. Click the game, then the cog beside the button Play, and choose Verify files. The program compares the files and offers to repair what is broken; accept that. A long bar is normal for a big game. Close the game before you begin and do not close Ubisoft Connect meanwhile. It worked when the check ends without errors and Play starts the game.

    # Xbox app: update or repair a game
    words: xbox app, game pass, xbox game repair, minecraft not starting, game pass game not starting, xbox app update
    on: 10, 11
    Open the Xbox app from Start. Under My Library find the game and click it, then More options (three dots) > Manage. Open the tab Files: Check for updates looks for a new version, and Verify and repair checks the files and loads broken ones again. Do not click Uninstall there. Leave the app open until it is done. It worked when the button says Play and the game starts. If the owner is signed out, they must sign in themselves.

    # Discord: push to talk and background noise
    words: push to talk, discord mic, voice activity, discord noise, discord mic always on, input sensitivity
    on: 10, 11
    Click the gear at the bottom left (User Settings) > Voice & Video. Under Input Mode choose Voice Activity so the microphone opens by itself when somebody speaks, or Push to Talk so it opens only while a key is held; then click Edit Keybind. Automatically determine input sensitivity sets the limit for noise. Test it with the green ring around the picture. If nothing on the screen does it: press the key wanted for Push to Talk; pick a key not used in games or for typing.

    # Discord: share your screen
    words: discord screen share, go live, share screen, stream to friends, screen dikhao discord
    on: 10, 11
    Do this only when the owner asks: others see everything on that screen. Join the voice channel. In the panel at the bottom left click the screen icon, choose one app rather than the whole screen, and click Go Live. Point at the small preview and click its gear for Stream Quality with Resolution and Frame Rate, or Change Window for another app. The options to end it are on the same preview. It worked when LIVE stands beside the owner's name.

    # Discord: mute a server or channel
    words: mute server, discord notifications, too many pings, mute channel, discord sound off, discord chup karo
    on: 10, 11
    Open the server, click its name at the top left and choose Notification Settings. Turn Mute Server on and choose how long, such as 1 hour or until it is turned back on. Messages that name the owner or call everyone still come through; Suppress @everyone and @here stops the calls to all. For one channel only, open it and click the bell at the top right. This changes it for the owner alone; the other members see nothing of it.

    # Discord: bold text, spoilers and code
    words: discord bold, discord spoiler, discord format, strikethrough, discord code, quote message
    on: 10, 11
    Click the message box and put signs around the words while typing: **bold**, *slanted*, ~~crossed out~~, ||spoiler|| hides the words until somebody clicks, and one ` on each side shows code. At the beginning of a line > makes a quote, # a big heading and - a list, each followed by a space. Read the text first, then click the send button. If nothing on the screen does it: Shift+Enter begins a new line without sending, and Enter sends at once.

    # OBS: record the screen or a game
    words: obs studio, obs record, record with obs, start recording, obs se record karo
    on: 10, 11
    Open OBS Studio. In the box Sources click + and choose Display Capture for the whole screen, Window Capture for one program or Game Capture for a game, then click OK twice. The preview must show the picture. In the box Controls at the bottom right click Start Recording, and Stop Recording at the end. Never click Start Streaming: that can go out in public. Record ten seconds first. File > Show Recordings opens the folder with the video.

    # OBS: choose the folder and get an MP4
    words: obs mp4, obs mkv, obs recording folder, where are obs recordings, convert mkv, obs video kaha hai
    on: 10, 11
    In OBS open Settings > Output. Recording Path is the folder, Recording Format the kind of file. MKV is the safe choice: the video survives if OBS or the PC crashes. To get an MP4 afterwards click File > Remux Recordings, pick the MKV and start it; the picture does not get worse. Settings > Advanced has Automatically remux to mp4 to do that after each recording. These settings are locked while a recording runs.

    # OBS: move, resize and crop the picture
    words: obs source, obs fit screen, obs crop, obs layers, webcam in corner, obs black border
    on: 10, 11
    Click a source in the list Sources: a red box appears around it in the preview. Drag inside to move it, drag a corner to resize it. What stands higher in the list lies on top, so drag the webcam above the game. The eye icon hides the source without deleting it. If nothing on the screen does it: hold Alt while dragging an edge to crop; Ctrl+F fits it to the screen, Ctrl+S stretches it, Ctrl+D puts it in the middle and Ctrl+R resets it.

    # OBS: sound is missing, too quiet or too loud
    words: obs no sound, obs audio, obs mic, obs too loud, obs volume, obs me awaaz nahi
    on: 10, 11
    Look at the Audio Mixer at the bottom while something plays. If a bar does not move, click its speaker icon in case it is muted, then open Settings > Audio and choose the right device under Desktop Audio and Mic/Auxiliary Audio. Drag the slider so that speech reaches the upper yellow part and never stays in the red. Edit > Advanced Audio Properties has more. Record ten seconds and listen before the real recording.

    # OBS: Game Capture stays black
    words: obs black screen, obs game not showing, game capture black, obs black, obs kala screen
    on: 10, 11
    Start the game first, then double-click the source Game Capture. Change Mode from Capture any fullscreen application to Capture specific window and choose the game under Window. If it stays black, use a Window Capture source, or Display Capture for the whole screen. For a program that is not a game always use Window Capture. SLI/Crossfire Capture Mode is slow and only the last try. It worked when the game shows in the preview.

    # OBS: use OBS as a webcam
    words: virtual camera, obs webcam, obs in zoom, obs in discord, obs camera
    on: 10, 11
    Set up the picture in OBS first, for example the webcam and a window. In the box Controls at the bottom right click Start Virtual Camera. In the other program, such as Zoom, Teams or Discord, open its video settings and choose OBS Virtual Camera as the camera. Others then see all that the OBS preview shows, so check it first. If it is not in the list, close that program and open it again. Stop Virtual Camera ends it.
    """#
}
