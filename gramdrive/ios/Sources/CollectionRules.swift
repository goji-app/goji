import Foundation

enum CollectionRules {
    static func visible(hidden: Bool, archived: Bool, trashed: Bool, favorite: Bool, section: String) -> Bool {
        if trashed { return section == "trash" }
        if hidden { return section == "hidden" }
        if archived { return section == "archived" }
        if section == "favorites" { return favorite }
        return section.isEmpty
    }

    static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
        ![".","..","teledrive.keybackup","teledrive.folders.json"].contains(name.lowercased()) &&
        name.utf8.count <= 255 && !name.contains("/") && !name.contains(":") &&
        !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}
