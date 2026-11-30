import Foundation
import UIKit
import FirebaseAuth

// MARK: - Data Models
struct AppealRequest: Codable {
    let userId: String
    let appealMessage: String
    let additionalInfo: String?
    let contactEmail: String
    let deviceInfo: DeviceInfo
    let appVersion: String
}

struct DeviceInfo: Codable {
    let platform: String
    let version: String
    let model: String
}

struct AppealResponse: Codable {
    let success: Bool
    let appealId: String?
    let ticketNumber: String?
    let message: String?
    let estimatedResponseTime: String?
    let priority: String?
    let status: String?
    let error: String?
    let code: String?
    let currentLength: Int?
    let requiredLength: Int?
    let existingAppeal: ExistingAppeal?
    let nextSteps: [String]?
    let supportInfo: SupportInfo?
}

struct ModerationReviewRequestPayload: Codable {
    let userId: String
    let contentType: String
    let contentId: String
    let moderationScope: String
    let reviewMessage: String
    let additionalInfo: String?
    let contactEmail: String
    let notificationId: String?
    let deviceInfo: DeviceInfo
    let appVersion: String
}

struct ModerationReviewCreateResponse: Codable {
    let success: Bool
    let reviewRequestId: String?
    let ticketNumber: String?
    let message: String?
    let estimatedResponseTime: String?
    let status: String?
    let error: String?
    let code: String?
    let existingRequest: ExistingAppeal?
}

struct ExistingAppeal: Codable {
    let ticketNumber: String
    let status: String
    let submittedAt: String
}

struct SupportInfo: Codable {
    let email: String
    let responseTime: String
    let ticketNumber: String
}

// MARK: - Appeal Service
@MainActor
class AppealService: ObservableObject {
    static let shared = AppealService()
    
    // Configuración del servidor - cambiar según tu setup
    private let baseURL = "https://moment-admin-panel.vercel.app" // 🔧 CAMBIAR POR TU URL
    
    init() {}

    /// Añade el ID token del usuario con sesión iniciada. Si no hay sesión o no se puede
    /// obtener el token, la petición se envía igualmente sin cabecera.
    private func authorized(_ request: URLRequest) async -> URLRequest {
        guard let user = Auth.auth().currentUser,
              let token = try? await user.getIDToken() else {
            return request
        }
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }
    
    func submitAppeal(
        userId: String,
        message: String,
        email: String,
        additionalInfo: String? = nil
    ) async throws -> AppealResponse {
        
        // Validaciones básicas
        guard !userId.isEmpty else {
            throw AppealError.invalidUserId
        }
        
        guard !message.isEmpty else {
            throw AppealError.emptyMessage
        }
        
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedMessage.count >= 50 else {
            throw AppealError.messageTooShort(current: trimmedMessage.count, required: 50)
        }
        
        guard trimmedMessage.count <= 2000 else {
            throw AppealError.messageTooLong(current: trimmedMessage.count)
        }
        
        guard !email.isEmpty, email.contains("@") else {
            throw AppealError.invalidEmail
        }
        
        // Construir URL
        guard let url = URL(string: "\(baseURL)/api/appeals-create") else {
            throw AppealError.invalidURL
        }
        
        // Preparar device info
        let deviceInfo = DeviceInfo(
            platform: "iOS",
            version: UIDevice.current.systemVersion,
            model: UIDevice.current.model
        )
        
        // Preparar request body
        let appealRequest = AppealRequest(
            userId: userId,
            appealMessage: trimmedMessage,
            additionalInfo: additionalInfo?.isEmpty == false ? additionalInfo : nil,
            contactEmail: email,
            deviceInfo: deviceInfo,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        )
        
        // Crear HTTP request
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        // Encodificar body
        do {
            request.httpBody = try JSONEncoder().encode(appealRequest)
        } catch {
            throw AppealError.encodingError
        }
        request = await authorized(request)
        
        // Realizar petición
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            
            // Verificar respuesta HTTP
            guard let httpResponse = response as? HTTPURLResponse else {
                throw AppealError.invalidResponse
            }
            
            // Decodificar respuesta
            let appealResponse = try JSONDecoder().decode(AppealResponse.self, from: data)
            
            // Manejar códigos de estado HTTP
            switch httpResponse.statusCode {
            case 201:
                // Éxito
                return appealResponse
                
            case 400:
                // Error de validación
                if let code = appealResponse.code {
                    switch code {
                    case "MESSAGE_TOO_SHORT":
                        throw AppealError.messageTooShort(
                            current: appealResponse.currentLength ?? 0,
                            required: appealResponse.requiredLength ?? 50
                        )
                    case "MESSAGE_TOO_LONG":
                        throw AppealError.messageTooLong(current: appealResponse.currentLength ?? 0)
                    case "USER_NOT_SUSPENDED":
                        throw AppealError.userNotSuspended
                    case "MISSING_REQUIRED_FIELDS":
                        throw AppealError.validationError("Faltan campos requeridos")
                    case "TOO_MANY_ATTACHMENTS":
                        throw AppealError.validationError("Demasiados archivos adjuntos")
                    default:
                        throw AppealError.validationError(appealResponse.error ?? "Error de validación")
                    }
                } else {
                    throw AppealError.validationError(appealResponse.error ?? "Error de validación")
                }
                
            case 404:
                throw AppealError.userNotFound
                
            case 409:
                // Ya existe una apelación
                throw AppealError.appealAlreadyExists(
                    ticketNumber: appealResponse.existingAppeal?.ticketNumber ?? "Desconocido",
                    status: appealResponse.existingAppeal?.status ?? "unknown"
                )
                
            case 429:
                throw AppealError.rateLimited
                
            case 500:
                throw AppealError.serverError
                
            default:
                throw AppealError.httpError(statusCode: httpResponse.statusCode)
            }
            
        } catch let error as AppealError {
            throw error
        } catch {
            // Error de red o decodificación
            if error is DecodingError {
                throw AppealError.decodingError
            } else {
                throw AppealError.networkError(error.localizedDescription)
            }
        }
    }
}

// MARK: - Appeal Errors
enum AppealError: LocalizedError, Equatable {
    case invalidUserId
    case emptyMessage
    case messageTooShort(current: Int, required: Int)
    case messageTooLong(current: Int)
    case invalidEmail
    case invalidURL
    case encodingError
    case decodingError
    case invalidResponse
    case userNotFound
    case userNotSuspended
    case appealAlreadyExists(ticketNumber: String, status: String)
    case reviewAlreadyExists(ticketNumber: String, status: String)
    case rateLimited
    case serverError
    case networkError(String)
    case validationError(String)
    case httpError(statusCode: Int)
    
    var errorDescription: String? {
        switch self {
        case .invalidUserId:
            return NSLocalizedString("appeal.errors.invalidUserId", comment: "")
        case .emptyMessage:
            return NSLocalizedString("appeal.errors.emptyMessage", comment: "")
        case .messageTooShort(let current, let required):
            return String(format: NSLocalizedString("appeal.errors.messageTooShort", comment: ""), current, required)
        case .messageTooLong(let current):
            return String(format: NSLocalizedString("appeal.errors.messageTooLong", comment: ""), current)
        case .invalidEmail:
            return NSLocalizedString("appeal.errors.invalidEmail", comment: "")
        case .invalidURL:
            return NSLocalizedString("appeal.errors.invalidURL", comment: "")
        case .encodingError:
            return NSLocalizedString("appeal.errors.encodingError", comment: "")
        case .decodingError:
            return NSLocalizedString("appeal.errors.decodingError", comment: "")
        case .invalidResponse:
            return NSLocalizedString("appeal.errors.invalidResponse", comment: "")
        case .userNotFound:
            return NSLocalizedString("appeal.errors.userNotFound", comment: "")
        case .userNotSuspended:
            return NSLocalizedString("appeal.errors.userNotSuspended", comment: "")
        case .appealAlreadyExists(let ticketNumber, let status):
            return String(format: NSLocalizedString("appeal.errors.appealAlreadyExists", comment: ""), status, ticketNumber)
        case .reviewAlreadyExists(let ticketNumber, let status):
            return String(format: NSLocalizedString("appeal.errors.reviewAlreadyExists", comment: ""), status, ticketNumber)
        case .rateLimited:
            return NSLocalizedString("appeal.errors.rateLimited", comment: "")
        case .serverError:
            return NSLocalizedString("appeal.errors.serverError", comment: "")
        case .networkError(let message):
            return String(format: NSLocalizedString("appeal.errors.networkError", comment: ""), message)
        case .validationError(let message):
            return message
        case .httpError(let statusCode):
            return String(format: NSLocalizedString("appeal.errors.httpError", comment: ""), statusCode)
        }
    }
    
    var recoverySuggestion: String? {
        switch self {
        case .messageTooShort:
            return NSLocalizedString("appeal.recovery.messageTooShort", comment: "")
        case .messageTooLong:
            return NSLocalizedString("appeal.recovery.messageTooLong", comment: "")
        case .invalidEmail:
            return NSLocalizedString("appeal.recovery.invalidEmail", comment: "")
        case .appealAlreadyExists:
            return NSLocalizedString("appeal.recovery.appealAlreadyExists", comment: "")
        case .reviewAlreadyExists:
            return NSLocalizedString("appeal.recovery.reviewAlreadyExists", comment: "")
        case .rateLimited:
            return NSLocalizedString("appeal.recovery.rateLimited", comment: "")
        case .networkError:
            return NSLocalizedString("appeal.recovery.networkError", comment: "")
        case .serverError:
            return NSLocalizedString("appeal.recovery.serverError", comment: "")
        default:
            return NSLocalizedString("appeal.recovery.default", comment: "")
        }
    }
}

// MARK: - Appeal Result
struct AppealResult {
    let success: Bool
    let ticketNumber: String?
    let message: String
    let estimatedResponseTime: String?
    let priority: String?
    let nextSteps: [String]
    
    init(from response: AppealResponse) {
        self.success = response.success
        self.ticketNumber = response.ticketNumber
        self.message = response.message ?? NSLocalizedString("appeal.result.processed", comment: "")
        self.estimatedResponseTime = response.estimatedResponseTime
        self.priority = response.priority
        self.nextSteps = response.nextSteps ?? []
    }
}


extension AppealService {
    func submitModerationReview(
        userId: String,
        contentType: String,
        contentId: String,
        moderationScope: String,
        message: String,
        email: String,
        additionalInfo: String? = nil,
        notificationId: String? = nil
    ) async throws -> ModerationReviewCreateResponse {
        guard !userId.isEmpty else {
            throw AppealError.invalidUserId
        }

        guard !contentId.isEmpty else {
            throw AppealError.validationError(NSLocalizedString("appeal.errors.invalidContent", comment: ""))
        }

        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedMessage.count >= 25 else {
            throw AppealError.messageTooShort(current: trimmedMessage.count, required: 25)
        }

        guard trimmedMessage.count <= 2000 else {
            throw AppealError.messageTooLong(current: trimmedMessage.count)
        }

        guard !email.isEmpty, email.contains("@") else {
            throw AppealError.invalidEmail
        }

        guard let url = URL(string: "\(baseURL)/api/moderation-review-create") else {
            throw AppealError.invalidURL
        }

        let deviceInfo = DeviceInfo(
            platform: "iOS",
            version: UIDevice.current.systemVersion,
            model: UIDevice.current.model
        )

        let reviewRequest = ModerationReviewRequestPayload(
            userId: userId,
            contentType: contentType,
            contentId: contentId,
            moderationScope: moderationScope,
            reviewMessage: trimmedMessage,
            additionalInfo: additionalInfo?.isEmpty == false ? additionalInfo : nil,
            contactEmail: email,
            notificationId: notificationId,
            deviceInfo: deviceInfo,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(reviewRequest)
        request = await authorized(request)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw AppealError.invalidResponse
            }

            let reviewResponse = try JSONDecoder().decode(ModerationReviewCreateResponse.self, from: data)

            switch httpResponse.statusCode {
            case 201:
                return reviewResponse
            case 400:
                if let code = reviewResponse.code {
                    switch code {
                    case "MESSAGE_TOO_SHORT":
                        throw AppealError.messageTooShort(current: trimmedMessage.count, required: 25)
                    case "MESSAGE_TOO_LONG":
                        throw AppealError.messageTooLong(current: trimmedMessage.count)
                    default:
                        throw AppealError.validationError(reviewResponse.error ?? "Error de validación")
                    }
                }
                throw AppealError.validationError(reviewResponse.error ?? "Error de validación")
            case 404:
                throw AppealError.userNotFound
            case 409:
                throw AppealError.reviewAlreadyExists(
                    ticketNumber: reviewResponse.existingRequest?.ticketNumber ?? "Desconocido",
                    status: reviewResponse.existingRequest?.status ?? "pending"
                )
            case 429:
                throw AppealError.rateLimited
            case 500:
                throw AppealError.serverError
            default:
                throw AppealError.httpError(statusCode: httpResponse.statusCode)
            }
        } catch let error as AppealError {
            throw error
        } catch {
            if error is DecodingError {
                throw AppealError.decodingError
            } else {
                throw AppealError.networkError(error.localizedDescription)
            }
        }
    }

    
    // MARK: - Fetch User Appeals
    func fetchUserAppeals(userId: String) async throws -> [AppealStatus] {
        guard !userId.isEmpty else {
            throw AppealError.invalidUserId
        }
        
        // Construir URL
        guard let url = URL(string: "\(baseURL)/api/appeals-status?userId=\(userId)") else {
            throw AppealError.invalidURL
        }
        
        // Crear HTTP request
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request = await authorized(request)
        
        // Realizar petición
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            
            // Verificar respuesta HTTP
            guard let httpResponse = response as? HTTPURLResponse else {
                throw AppealError.invalidResponse
            }
            
            // Decodificar respuesta
            switch httpResponse.statusCode {
            case 200:
                let appealsResponse = try JSONDecoder().decode(AppealsListResponse.self, from: data)
                return appealsResponse.appeals.map { AppealStatus(from: $0) }
                
            case 404:
                // No hay apelaciones - devolver array vacío
                return []
                
            case 400:
                let errorResponse = try? JSONDecoder().decode(AppealResponse.self, from: data)
                throw AppealError.validationError(errorResponse?.error ?? "Error de validación")
                
            case 500:
                throw AppealError.serverError
                
            default:
                throw AppealError.httpError(statusCode: httpResponse.statusCode)
            }
            
        } catch let error as AppealError {
            throw error
        } catch {
            if error is DecodingError {
                throw AppealError.decodingError
            } else {
                throw AppealError.networkError(error.localizedDescription)
            }
        }
    }
    
    // MARK: - Fetch Single Appeal by Ticket
    func fetchAppealByTicket(ticketNumber: String) async throws -> AppealStatus {
        guard !ticketNumber.isEmpty else {
            throw AppealError.validationError("Número de ticket requerido")
        }
        
        // Construir URL
        guard let url = URL(string: "\(baseURL)/api/appeals-status?ticketNumber=\(ticketNumber)") else {
            throw AppealError.invalidURL
        }
        
        // Crear HTTP request
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request = await authorized(request)
        
        // Realizar petición
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            
            guard let httpResponse = response as? HTTPURLResponse else {
                throw AppealError.invalidResponse
            }
            
            switch httpResponse.statusCode {
            case 200:
                let appealResponse = try JSONDecoder().decode(SingleAppealResponse.self, from: data)
                return AppealStatus(from: appealResponse.appeal)
                
            case 404:
                throw AppealError.validationError("Apelación no encontrada")
                
            case 400:
                let errorResponse = try? JSONDecoder().decode(AppealResponse.self, from: data)
                throw AppealError.validationError(errorResponse?.error ?? "Error de validación")
                
            case 500:
                throw AppealError.serverError
                
            default:
                throw AppealError.httpError(statusCode: httpResponse.statusCode)
            }
            
        } catch let error as AppealError {
            throw error
        } catch {
            if error is DecodingError {
                throw AppealError.decodingError
            } else {
                throw AppealError.networkError(error.localizedDescription)
            }
        }
    }

    func fetchUserModerationReviews(userId: String) async throws -> [ModerationReviewStatus] {
        guard !userId.isEmpty else {
            throw AppealError.invalidUserId
        }

        guard let url = URL(string: "\(baseURL)/api/moderation-review-requests?userId=\(userId)") else {
            throw AppealError.invalidURL
        }

        let request = await authorized(URLRequest(url: url))
        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw AppealError.invalidResponse
        }

        switch httpResponse.statusCode {
        case 200:
            let decoded = try JSONDecoder().decode(ModerationReviewListResponse.self, from: data)
            return decoded.requests.map { ModerationReviewStatus(from: $0) }
        case 404:
            return []
        case 400:
            let errorResponse = try? JSONDecoder().decode(AppealResponse.self, from: data)
            throw AppealError.validationError(errorResponse?.error ?? "Error de validación")
        case 500:
            throw AppealError.serverError
        default:
            throw AppealError.httpError(statusCode: httpResponse.statusCode)
        }
    }
}

// MARK: - Additional Response Models
struct AppealsListResponse: Codable {
    let success: Bool
    let appeals: [AppealResponseData]
    let total: Int
    let summary: AppealsSummary
    let timestamp: String
}

struct SingleAppealResponse: Codable {
    let success: Bool
    let appeal: AppealResponseData
    let message: String
    let timestamp: String
}

struct AppealResponseData: Codable {
    let id: String
    let ticketNumber: String
    let status: String
    let priority: String
    let appealMessage: String
    let additionalInfo: String?
    let contactEmail: String
    let suspensionReason: String?
    let suspensionDate: String?
    let suspensionExpiry: String?
    let submittedAt: String
    let reviewedAt: String?
    let resolvedAt: String?
    let moderatorId: String?
    let moderatorNotes: String?
    let estimatedResponseTime: String
    let nextSteps: [String]
    let statusDescription: String
    let progress: AppealProgress?
    let timeline: [AppealTimelineEvent]?
}

struct AppealsSummary: Codable {
    let pending: Int
    let reviewing: Int
    let approved: Int
    let denied: Int
    let requires_info: Int
}

struct ModerationReviewListResponse: Codable {
    let success: Bool
    let requests: [ModerationReviewStatusResponse]
    let stats: ModerationReviewSummary?
}

struct ModerationReviewSummary: Codable {
    let total: Int
    let pending: Int
    let reviewing: Int
    let approved: Int
    let denied: Int
    let requires_info: Int
}

struct ModerationReviewStatusResponse: Codable {
    let id: String
    let ticketNumber: String
    let status: String
    let priority: String?
    let reviewMessage: String
    let additionalInfo: String?
    let contactEmail: String
    let contentType: String
    let contentId: String
    let moderationScope: String
    let moderationCategory: String?
    let submittedAt: String?
    let reviewedAt: String?
    let resolvedAt: String?
    let moderatorId: String?
    let moderatorNotes: String?
    let estimatedResponseTime: String?
}

struct AppealProgress: Codable {
    let percentage: Int
    let currentStage: String
    let totalStages: Int
}

struct AppealTimelineEvent: Codable {
    let date: String
    let event: String
    let description: String
    let moderator: String?
}

struct ModerationReviewStatus: Identifiable {
    let id: String
    let ticketNumber: String
    let status: String
    let priority: String
    let reviewMessage: String
    let additionalInfo: String?
    let contactEmail: String
    let contentType: String
    let contentId: String
    let moderationScope: String
    let moderationCategory: String?
    let submittedAt: String
    let reviewedAt: String?
    let resolvedAt: String?
    let moderatorId: String?
    let moderatorNotes: String?
    let estimatedResponseTime: String
}

// MARK: - AppealStatus Extension
extension AppealStatus {
    init(from response: AppealResponseData) {
        self.id = response.id
        self.ticketNumber = response.ticketNumber
        self.status = response.status
        self.priority = response.priority
        self.appealMessage = response.appealMessage
        self.additionalInfo = response.additionalInfo
        self.contactEmail = response.contactEmail
        self.suspensionReason = response.suspensionReason
        self.suspensionDate = response.suspensionDate
        self.suspensionExpiry = response.suspensionExpiry
        self.submittedAt = response.submittedAt
        self.reviewedAt = response.reviewedAt
        self.resolvedAt = response.resolvedAt
        self.moderatorId = response.moderatorId
        self.moderatorNotes = response.moderatorNotes
        self.estimatedResponseTime = response.estimatedResponseTime
        self.nextSteps = response.nextSteps
        self.statusDescription = response.statusDescription
    }
}

extension ModerationReviewStatus {
    init(from response: ModerationReviewStatusResponse) {
        self.id = response.id
        self.ticketNumber = response.ticketNumber
        self.status = response.status
        self.priority = response.priority ?? "medium"
        self.reviewMessage = response.reviewMessage
        self.additionalInfo = response.additionalInfo
        self.contactEmail = response.contactEmail
        self.contentType = response.contentType
        self.contentId = response.contentId
        self.moderationScope = response.moderationScope
        self.moderationCategory = response.moderationCategory
        self.submittedAt = response.submittedAt ?? ""
        self.reviewedAt = response.reviewedAt
        self.resolvedAt = response.resolvedAt
        self.moderatorId = response.moderatorId
        self.moderatorNotes = response.moderatorNotes
        self.estimatedResponseTime = response.estimatedResponseTime ?? "24-72h"
    }
}
