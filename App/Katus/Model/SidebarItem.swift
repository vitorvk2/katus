/// What the main window's sidebar can select.
enum SidebarItem: Hashable {
    case newJob
    case desk
    case job(String)
    case routing
    case memory
}
