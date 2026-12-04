import SwiftUI
import Foundation

let arguments = ProcessInfo.processInfo.arguments
if let index = arguments.firstIndex(of: "--git-credential"), arguments.count > index + 2 {
    let aliases: [String] = arguments.count > index + 4 ? ((try? JSONDecoder().decode([String].self, from: Data(arguments[index + 3].utf8))) ?? []) : []
    if arguments.last == "get" { Keychain.credentialHelper(account: arguments[index + 1], allowedHost: arguments[index + 2], aliases: aliases) }
    exit(0)
}
YasinJrApp.main()
