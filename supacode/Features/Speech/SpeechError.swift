import Foundation

/// Why a message is not read aloud. `code` is part of the remote protocol.
nonisolated enum SpeechError: Error, Equatable, Sendable {
  case noMessage
  case notInstalled
  /// The voice cannot be installed or started here; the text says why.
  case unavailable(String)
  case transcriptUnreadable
  /// Neither the agent's files nor the screen gave its last message.
  case messageNotFound
  /// The voice could not make every sentence of the message.
  case synthesis
  case playback
  case invalid(String)
  /// The connection already waits for as many answers as it may.
  case busy
  /// Another Mac refused, or could not be reached; the text is its reason.
  case remote(String)

  var code: String {
    switch self {
    case .noMessage: "speech_no_message"
    case .notInstalled: "speech_not_installed"
    case .unavailable: "speech_unavailable"
    case .transcriptUnreadable, .messageNotFound, .synthesis, .playback, .remote: "speech_failed"
    case .invalid: "speech_invalid"
    case .busy: "speech_busy"
    }
  }

  var message: String {
    switch self {
    case .noMessage: "the agent has not written anything in this turn yet"
    case .notInstalled: "the voice is not installed on the Mac (Settings > Developer > Read Aloud)"
    case .unavailable(let reason): reason
    case .transcriptUnreadable: "the agent's transcript could not be read"
    case .messageNotFound: "the agent's last message was not found"
    case .synthesis: "the message could not be read to the end"
    case .busy: "too many requests are waiting"
    case .playback: "a part of the message could not be played"
    case .invalid(let reason), .remote(let reason): reason
    }
  }
}
