//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import SwiftUI

@main struct MyApp: App {
    @NSApplicationDelegateAdaptor(QuitDelegate.self) private var quitDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .defaultSize(width: 1280, height: 850)
        Settings {
            ConverterSettingsView()
        }
    }
}
