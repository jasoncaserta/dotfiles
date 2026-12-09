// Keeps the Behringer BIGFOOT's play-through ("Thru" in Audio MIDI Setup) off.
// macOS turns it back on whenever the mic reconnects (e.g. KVM switch).
import CoreAudio
import Foundation

let deviceName = "BIGFOOT"

func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ el: UInt32 = 0) -> AudioObjectPropertyAddress {
  AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: el)
}

func devices() -> [AudioDeviceID] {
  var a = addr(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
  var size: UInt32 = 0
  AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
  var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
  AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids)
  return ids
}

func name(_ id: AudioDeviceID) -> String {
  var a = addr(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal)
  var cf: CFString = "" as CFString
  var size = UInt32(MemoryLayout<CFString>.size)
  _ = withUnsafeMutablePointer(to: &cf) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0) }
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
      AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v)
      if v != 0 {
        var off: UInt32 = 0
        let st = AudioObjectSetPropertyData(d, &a, 0, nil, 4, &off)
        print("\(Date()) device \(d) scope \(s): thru \(v) -> 0 (status \(st))")
      }
    }
  }
}

func scheduleFix() {
  // Re-apply a few times: the device can finish initializing after it appears.
  for delay in [0.5, 2.0, 5.0] {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { disableThru() }
  }
}

setvbuf(stdout, nil, _IOLBF, 0)
var listen = addr(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &listen, DispatchQueue.main) { _, _ in scheduleFix() }
print("\(Date()) bigfoot-thru started")
disableThru()
dispatchMain()
