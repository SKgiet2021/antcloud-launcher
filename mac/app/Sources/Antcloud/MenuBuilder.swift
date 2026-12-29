import AntcloudKit
import AppKit
import VegaKit

@MainActor
enum MenuBuilder {
    static func install(appDelegate: AppDelegate) {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu(title: "Antcloud")
        appMenuItem.submenu = appMenu
        appMenu.addItem(item("About Antcloud", action: selector("orderFrontStandardAboutPanel:")))
        appMenu.addItem(.separator())
        appMenu.addItem(command(.settings, appDelegate, key: ","))
        appMenu.addItem(.separator())
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Services")
        servicesItem.submenu = servicesMenu
        appMenu.addItem(servicesItem)
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(.separator())
        appMenu.addItem(item("Hide Antcloud", action: selector("hide:"), key: "h", modifiers: [.command]))
        appMenu.addItem(
            item("Hide Others", action: selector("hideOtherApplications:"), key: "h", modifiers: [.command, .option])
        )
        appMenu.addItem(item("Show All", action: selector("unhideAllApplications:")))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Quit Antcloud", action: selector("terminate:"), key: "q", modifiers: [.command]))

        // File menu
        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "File")
        fileMenuItem.submenu = fileMenu
        fileMenu.addItem(item("Close Window", action: selector("performClose:"), key: "w", modifiers: [.command]))

        // Edit menu (needed for copy/paste/undo inside the web view)
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenuItem.submenu = editMenu
        editMenu.addItem(item("Undo", action: selector("undo:"), key: "z", modifiers: [.command]))
        editMenu.addItem(item("Redo", action: selector("redo:"), key: "z", modifiers: [.command, .shift]))
        editMenu.addItem(.separator())
        editMenu.addItem(item("Cut", action: selector("cut:"), key: "x", modifiers: [.command]))
        editMenu.addItem(item("Copy", action: selector("copy:"), key: "c", modifiers: [.command]))
        editMenu.addItem(item("Paste", action: selector("paste:"), key: "v", modifiers: [.command]))
        editMenu.addItem(item("Delete", action: selector("delete:")))
        editMenu.addItem(item("Select All", action: selector("selectAll:"), key: "a", modifiers: [.command]))

        // View menu
        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: "View")
        viewMenuItem.submenu = viewMenu
        viewMenu.addItem(command(.home, appDelegate, key: "1"))
        viewMenu.addItem(command(.history, appDelegate, key: "2"))
        viewMenu.addItem(command(.speedTest, appDelegate, key: "3"))
        viewMenu.addItem(command(.logs, appDelegate, key: "4"))
        viewMenu.addItem(.separator())
        let backItem = item("Back", action: #selector(AppDelegate.goBack(_:)), key: "[", modifiers: [.command])
        backItem.target = appDelegate
        viewMenu.addItem(backItem)
        #if DEBUG
        let reloadItem = item("Reload", action: #selector(AppDelegate.reloadPage(_:)), key: "r", modifiers: [.command])
        reloadItem.target = appDelegate
        viewMenu.addItem(reloadItem)
        #endif
        viewMenu.addItem(.separator())
        viewMenu.addItem(
            item("Enter Full Screen", action: selector("toggleFullScreen:"), key: "f", modifiers: [.command, .control])
        )

        // PC menu
        let pcMenuItem = NSMenuItem()
        mainMenu.addItem(pcMenuItem)
        let pcMenu = NSMenu(title: "PC")
        pcMenuItem.submenu = pcMenu
        pcMenu.addItem(command(.start, appDelegate))
        pcMenu.addItem(command(.stop, appDelegate, key: "x", modifiers: [.command, .shift]))
        pcMenu.addItem(.separator())
        pcMenu.addItem(command(.showStream, appDelegate, key: "0"))
        pcMenu.addItem(command(.smallStream, appDelegate))
        pcMenu.addItem(command(.microphone, appDelegate))
        pcMenu.addItem(command(.sendClipboard, appDelegate, key: "v", modifiers: [.command, .shift]))
        pcMenu.addItem(.separator())
        pcMenu.addItem(vega(.ask, appDelegate, showsShortcut: true))
        pcMenu.addItem(vega(.stop, appDelegate))

        // Recording menu
        let recordingMenuItem = NSMenuItem()
        mainMenu.addItem(recordingMenuItem)
        let recordingMenu = NSMenu(title: "Recording")
        recordingMenuItem.submenu = recordingMenu
        recordingMenu.addItem(command(.record, appDelegate, key: "r", modifiers: [.command, .shift]))
        recordingMenu.addItem(command(.pause, appDelegate, key: "p", modifiers: [.command, .shift]))
        recordingMenu.addItem(.separator())
        recordingMenu.addItem(command(.screenshot, appDelegate, key: "s", modifiers: [.command, .shift]))
        recordingMenu.addItem(command(.saveReplay, appDelegate))

        // Window menu
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenuItem.submenu = windowMenu
        let showItem = item("Show Antcloud", action: #selector(AppDelegate.showMainWindowAction(_:)))
        showItem.target = appDelegate
        windowMenu.addItem(showItem)
        windowMenu.addItem(.separator())
        windowMenu.addItem(item("Minimize", action: selector("performMiniaturize:"), key: "m", modifiers: [.command]))
        windowMenu.addItem(item("Zoom", action: selector("performZoom:")))
        windowMenu.addItem(.separator())
        windowMenu.addItem(item("Bring All to Front", action: selector("arrangeInFront:")))
        NSApp.windowsMenu = windowMenu

        // Help menu
        let helpMenuItem = NSMenuItem()
        mainMenu.addItem(helpMenuItem)
        let helpMenu = NSMenu(title: "Help")
        helpMenuItem.submenu = helpMenu
        let helpItem = item("Antcloud Help", action: #selector(AppDelegate.showHelp(_:)))
        helpItem.target = appDelegate
        helpMenu.addItem(helpItem)
        helpMenu.addItem(command(.vega, appDelegate, key: "k"))
        helpMenu.addItem(command(.shortcuts, appDelegate, key: "/"))
        helpMenu.addItem(.separator())
        helpMenu.addItem(command(.legal, appDelegate))
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = mainMenu
    }

    static func command(
        _ command: MenuCommand,
        _ appDelegate: AppDelegate,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = [.command]
    ) -> NSMenuItem {
        let menuItem = item(
            command.title,
            action: #selector(AppDelegate.runMenuCommand(_:)),
            key: key,
            modifiers: modifiers
        )
        menuItem.target = appDelegate
        menuItem.representedObject = command
        return menuItem
    }

    /// A Vega item the app carries out itself; hidden while Vega is off.
    static func vega(
        _ command: VegaMenuCommand,
        _ appDelegate: AppDelegate,
        title: String? = nil,
        showsShortcut: Bool = false
    ) -> NSMenuItem {
        let menuItem = item(title ?? command.title, action: #selector(AppDelegate.runVegaMenuCommand(_:)))
        menuItem.target = appDelegate
        menuItem.representedObject = command
        if showsShortcut {
            menuItem.attributedTitle = withShortcut(command.title, VegaDesk.shortcut)
        }
        return menuItem
    }

    /// The bar's shortcut is a Carbon hot key. A menu key equivalent could make
    /// it fire twice, so the item only shows the keys, in its title.
    private static func withShortcut(_ title: String, _ shortcut: String) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        let text = NSMutableAttributedString(string: title, attributes: [.font: font])
        text.append(NSAttributedString(
            string: "  \(shortcut)",
            attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        ))
        return text
    }

    private static func item(
        _ title: String,
        action: Selector?,
        key: String = "",
        modifiers: NSEvent.ModifierFlags = [.command]
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty {
            menuItem.keyEquivalentModifierMask = modifiers
        }
        return menuItem
    }

    private static func selector(_ name: String) -> Selector {
        NSSelectorFromString(name)
    }
}
