import Foundation

/// Both ⌘ keys held down together, left and right: Draw a Song's shortcut. Fed the modifier
/// flags' raw value each time a modifier key goes down or up (only those: no other key is
/// looked at). Fires each time the second ⌘ goes down: holding one and pressing the other again
/// fires again (the globe opens, then closes).
public struct CommandChord {
    /// The device-dependent bits for each ⌘ key (IOKit's NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK).
    public static let leftCommand: UInt = 0x08
    public static let rightCommand: UInt = 0x10
    /// Shift, Control and Option (NSEvent.ModifierFlags): with any of them down it's something else.
    static let others: UInt = (1 << 17) | (1 << 18) | (1 << 19)

    private var armed = true

    public init() {}

    /// True when this change makes the chord.
    public mutating func update(_ flags: UInt) -> Bool {
        let both = Self.leftCommand | Self.rightCommand
        guard flags & both == both else {
            armed = true
            return false
        }
        // Both still down as another modifier goes down or up: not a new press.
        guard armed, flags & Self.others == 0 else { return false }
        armed = false
        return true
    }
}
