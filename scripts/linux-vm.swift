// Boot only the supplied kernel and RAM disk. No host shares, disks or network.
import Foundation
import Virtualization

final class Observer: NSObject, VZVirtualMachineDelegate {
    func guestDidStop(_ virtualMachine: VZVirtualMachine) { exit(0) }
    func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        fputs("VM error \(error)\n", stderr)
        exit(1)
    }
}

let boot = VZLinuxBootLoader(kernelURL: URL(fileURLWithPath: CommandLine.arguments[1]))
boot.initialRamdiskURL = URL(fileURLWithPath: CommandLine.arguments[2])
boot.commandLine = "console=hvc0 quiet panic=-1 rdinit=/init"
let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
serial.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: nil, fileHandleForWriting: .standardOutput)
let conf = VZVirtualMachineConfiguration()
conf.bootLoader = boot
conf.cpuCount = 3
conf.memorySize = 1536 * 1024 * 1024
conf.serialPorts = [serial]
conf.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
try conf.validate()
let observer = Observer()
let machine = VZVirtualMachine(configuration: conf)
machine.delegate = observer
machine.start { result in
    if case .failure(let error) = result {
        fputs("Could not start offline test VM \(error)\n", stderr)
        exit(1)
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 150) {
    fputs("Timed out waiting for guest\n", stderr)
    exit(1)
}
dispatchMain()
