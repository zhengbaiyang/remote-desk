import Foundation
import RemoteDeskCore
import RemoteDeskAgentLib

final class ExitCodeBox: @unchecked Sendable {
    var code: Int32 = 0
}

let arguments = Array(CommandLine.arguments.dropFirst())
let exitBox = ExitCodeBox()
let completionSemaphore = DispatchSemaphore(value: 0)

Task.detached {
    let runner = AgentCliRunner()
    exitBox.code = await runner.run(arguments: arguments)
    completionSemaphore.signal()
}

completionSemaphore.wait()
exit(exitBox.code)
