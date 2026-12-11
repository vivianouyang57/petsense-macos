import AppKit

@main
enum FloatingCallBarChecks {
    @MainActor static func main() {
        let screen = NSRect(x: 0, y: 0, width: 1280, height: 720)
        for y: CGFloat in [40, 540] {
            let position = NSPoint(x: 500, y: y)
            let open = PetCallLayout(petOrigin: position, screen: screen, active: true)
            precondition(screen.contains(open.window))
            precondition(open.window.minY + open.pet.minY == y && !open.bar.intersects(open.pet))
            let close = PetCallLayout(petOrigin: position, screen: screen, active: false)
            precondition(close.window.origin == position && close.window.size == PetCallLayout.petSize && close.bar.isEmpty)
            let compact = PetCallLayout(petOrigin: position, screen: screen, active: true, expanded: false)
            precondition(screen.contains(compact.window) && compact.window.minY + compact.pet.minY == y)
            precondition(compact.bar.height < open.bar.height && compact.bar.height > 0)
        }

        let pet = PetState()
        pet.realtimeVoice.simulateConnectedWithoutAudio()
        precondition(pet.cloudCallPhase == .connected && pet.showCloudCallText)
        pet.toggleCloudCallText()
        precondition(!pet.showCloudCallText && pet.cloudCallPhase == .connected)
        pet.setCloudCamera(false)
        precondition(!pet.cloudCameraRequested && pet.cloudCallPhase == .connected)
        pet.toggleCloudCallText()
        precondition(pet.showCloudCallText && pet.cloudCallPhase == .connected)
        pet.hangUpCloudCall()
        precondition(pet.cloudCallPhase == .ended && !pet.cloudCameraRequested && pet.cloudCallCaption == nil)
        print("PASS: floating layout, hide/show without hang-up, camera off without hang-up, and call cleanup")
    }
}
