// Keeps the Behringer BIGFOOT's play-through ("Thru" in Audio MIDI Setup) off.
// macOS turns it back on whenever the mic reconnects (e.g. KVM switch).
import CoreAudio
import Foundation

let deviceName = "BIGFOOT"

func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ el: UInt32 = 0) -> AudioObjectPropertyAddress {
  AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: el)
}

func readOK(_ status: OSStatus, _ property: String) -> Bool {
  if status == noErr { return true }
  print("\(Date()) cannot read \(property) (status \(status))")
  return false
}

func devices() -> [AudioDeviceID] {
  var a = addr(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
  var size: UInt32 = 0
  let system = AudioObjectID(kAudioObjectSystemObject)
  guard readOK(AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size), "device count"), size > 0 else { return [] }
  var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
  guard readOK(AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids), "devices") else { return [] }
  return Array(ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size))
}

func name(_ id: AudioDeviceID) -> String {
  var a = addr(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal)
  var cf: CFString = "" as CFString
  var size = UInt32(MemoryLayout<CFString>.size)
  let status = withUnsafeMutablePointer(to: &cf) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0) }
  guard readOK(status, "device \(id) name") else { return "" }
  return cf as String
}

let scopes: [AudioObjectPropertyScope] = [kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyScopePlayThrough]

func disableThru() {
  for d in devices() where name(d).contains(deviceName) {
    for s in scopes {
      var a = addr(kAudioDevicePropertyPlayThru, s)
      guard AudioObjectHasProperty(d, &a) else { continue }
      var v: UInt32 = 0
      var size = UInt32(4)
      guard readOK(AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v), "device \(d) scope \(s) thru") else { continue }
      if v != 0 {
        var off: UInt32 = 0
        let st = AudioObjectSetPropertyData(d, &a, 0, nil, 4, &off)
        print("\(Date()) device \(d) scope \(s): thru \(v) -> 0 (status \(st))")
      }
    }
  }
}

// The listener and retries run on the main queue. A new reconnect supersedes old retries.
var generation = 0
func scheduleFix() {
  generation += 1
  let current = generation
  // Re-apply a few times: the device can finish initializing after it appears.
  for delay in [0.5, 2.0, 5.0] {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { if current == generation { disableThru() } }
  }
}

setvbuf(stdout, nil, _IOLBF, 0)
var listen = addr(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &listen, DispatchQueue.main) { _, _ in scheduleFix() }
guard status == noErr else {
  print("\(Date()) device listener registration failed (status \(status))")
  exit(1) // launchd KeepAlive retries registration.
}
print("\(Date()) bigfoot-thru started")
disableThru()
dispatchMain()
