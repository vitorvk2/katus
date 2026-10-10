/// What the main window's sidebar can select.
enum SidebarItem: Hashable {
    case newJob
    case job(String)
    case routing
    case memory
    case schedules
}
