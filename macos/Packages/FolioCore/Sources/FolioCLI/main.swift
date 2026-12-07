import FolioAgent
import Foundation

// folio-cli: Folio's AI interface — `folio-cli mcp` for MCP clients, other commands for shells.
let arguments = Array(CommandLine.arguments.dropFirst())
// Not for people: how Folio runs a reading chat's agent so that it ends with Folio (AgentGuard).
if arguments.first == "agent-guard" { AgentGuard.run(Array(arguments.dropFirst())) }
let status = await AgentCLI.main(arguments)
exit(status)
