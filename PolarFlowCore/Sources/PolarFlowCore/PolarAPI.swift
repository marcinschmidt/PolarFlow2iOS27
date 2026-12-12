import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum PolarEndpoints {
    public static let authorize = URL(string: "https://flow.polar.com/oauth2/authorization")!
    public static let token = URL(string: "https://polarremote.com/v2/oauth2/token")!
    public static let apiBase = URL(string: "https://www.polaraccesslink.com/v3")!
    public static let scope = "accesslink.read_all"
}

public struct PolarClientCredentials: Sendable {
    public let clientID: String
    public let clientSecret: String
    public let redirectURI: String

    public init(clientID: String, clientSecret: String, redirectURI: String) {
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.redirectURI = redirectURI
    }

    public var isConfigured: Bool {
        !clientID.isEmpty && !clientSecret.isEmpty && !clientID.hasPrefix("$(")
    }
}

public enum PolarAPIError: Error, Equatable, LocalizedError {
    case notConfigured
    case unauthorized
    case missingConsents
    case rateLimited(retryAfter: TimeInterval?)
    case http(status: Int, body: String)
    case invalidResponse
    case stateMismatch
    case authorizationDenied(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Brak Client ID / Client Secret Polar AccessLink. Uzupełnij Config/Secrets.xcconfig."
        case .unauthorized:
            return "Token Polar wygasł lub został unieważniony. Połącz konto ponownie."
        case .missingConsents:
            return "Zaakceptuj wymagane zgody w serwisie Polar Flow i spróbuj ponownie."
        case .rateLimited:
            return "Przekroczono limit zapytań Polar AccessLink. Spróbuj później."
        case let .http(status, body):
            return "Błąd Polar API (HTTP \(status)): \(body.prefix(200))"
        case .invalidResponse:
            return "Nieprawidłowa odpowiedź serwera Polar."
        case .stateMismatch:
            return "Niezgodny parametr state w odpowiedzi OAuth."
        case let .authorizationDenied(reason):
            return "Autoryzacja odrzucona: \(reason)"
        }
    }
}

/// Abstrakcja transportu – w testach podmieniana na atrapę.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PolarAPIError.invalidResponse }
        return (data, http)
    }
}

/// Klient Polar AccessLink v3 (OAuth2, rejestracja użytkownika, tętno całodobowe, treningi).
public struct PolarAPIClient: Sendable {
    public let credentials: PolarClientCredentials
    let transport: HTTPTransport

    public init(credentials: PolarClientCredentials, transport: HTTPTransport = URLSessionTransport()) {
        self.credentials = credentials
        self.transport = transport
    }

    // MARK: OAuth

    public func authorizationURL(state: String) -> URL {
        var c = URLComponents(url: PolarEndpoints.authorize, resolvingAgainstBaseURL: false)!
        c.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: credentials.clientID),
            URLQueryItem(name: "redirect_uri", value: credentials.redirectURI),
            URLQueryItem(name: "scope", value: PolarEndpoints.scope),
            URLQueryItem(name: "state", value: state),
        ]
        return c.url!
    }

    /// Wyciąga `code` z adresu przekierowania i weryfikuje `state`.
    public static func authorizationCode(from callback: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let error = items.first(where: { $0.name == "error" })?.value {
            throw PolarAPIError.authorizationDenied(error)
        }
        guard items.first(where: { $0.name == "state" })?.value == expectedState else {
            throw PolarAPIError.stateMismatch
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw PolarAPIError.invalidResponse
        }
        return code
    }

    public func exchangeCode(_ code: String) async throws -> PolarToken {
        guard credentials.isConfigured else { throw PolarAPIError.notConfigured }
        var request = URLRequest(url: PolarEndpoints.token)
        request.httpMethod = "POST"
        let basic = Data("\(credentials.clientID):\(credentials.clientSecret)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.formEncode([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": credentials.redirectURI,
        ])
        let data = try await perform(request, allowed: [200])
        return try JSONDecoder().decode(PolarToken.self, from: data)
    }

    /// Rejestruje użytkownika u partnera (wymagane przed pobieraniem danych). 409 = już zarejestrowany.
    public func registerUser(token: PolarToken) async throws {
        var request = authorized(path: "users", token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["member-id": "pf2h-\(token.userID)"])
        _ = try await perform(request, allowed: [200, 201, 409])
    }

    /// Wyrejestrowanie – unieważnia token po stronie Polar.
    public func deregisterUser(token: PolarToken) async throws {
        var request = authorized(path: "users/\(token.userID)", token: token)
        request.httpMethod = "DELETE"
        _ = try await perform(request, allowed: [200, 204, 404])
    }

    // MARK: Data

    /// GET /v3/users/continuous-heart-rate/{date}; nil gdy brak danych (404/204).
    public func continuousHeartRate(date: String, token: PolarToken) async throws -> ContinuousHeartRateDay? {
        let request = authorized(path: "users/continuous-heart-rate/\(date)", token: token)
        let (data, response) = try await transport.send(request)
        switch response.statusCode {
        case 200:
            return try JSONDecoder().decode(ContinuousHeartRateDay.self, from: data)
        case 204, 404:
            return nil
        default:
            throw Self.error(for: response, data: data)
        }
    }

    /// GET /v3/exercises?samples=true – treningi przesłane do Flow w ciągu ostatnich 30 dni.
    public func exercises(token: PolarToken) async throws -> [PolarExercise] {
        var request = authorized(path: "exercises", token: token)
        var c = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "samples", value: "true")]
        request.url = c.url
        let (data, response) = try await transport.send(request)
        switch response.statusCode {
        case 200:
            if data.isEmpty { return [] }
            return try JSONDecoder().decode([PolarExercise].self, from: data)
        case 204:
            return []
        default:
            throw Self.error(for: response, data: data)
        }
    }

    /// GET /v3/users/nightly-recharge – Nightly Recharge z ostatnich 28 dni (RMSSD nocne).
    public func nightlyRecharges(token: PolarToken) async throws -> [NightlyRecharge] {
        let request = authorized(path: "users/nightly-recharge", token: token)
        let (data, response) = try await transport.send(request)
        switch response.statusCode {
        case 200:
            if data.isEmpty { return [] }
            return try JSONDecoder().decode(NightlyRechargeList.self, from: data).recharges
        case 204, 404:
            return []
        default:
            throw Self.error(for: response, data: data)
        }
    }

    // MARK: Helpers

    private func authorized(path: String, token: PolarToken) -> URLRequest {
        var request = URLRequest(url: PolarEndpoints.apiBase.appendingPathComponent(path))
        request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 60
        return request
    }

    private func perform(_ request: URLRequest, allowed: Set<Int>) async throws -> Data {
        let (data, response) = try await transport.send(request)
        guard allowed.contains(response.statusCode) else {
            throw Self.error(for: response, data: data)
        }
        return data
    }

    static func error(for response: HTTPURLResponse, data: Data) -> PolarAPIError {
        switch response.statusCode {
        case 401: return .unauthorized
        case 403: return .missingConsents
        case 429:
            let reset = (response.value(forHTTPHeaderField: "RateLimit-Reset") ?? "")
                .split(separator: ",").compactMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }.first
            return .rateLimited(retryAfter: reset)
        default:
            return .http(status: response.statusCode, body: String(decoding: data, as: UTF8.self))
        }
    }

    static func formEncode(_ params: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = params
            .sorted { $0.key < $1.key }
            .map { key, value in
                "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
            }
            .joined(separator: "&")
        return Data(body.utf8)
    }
}
