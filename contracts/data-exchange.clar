;; Data Exchange Contract
;; Facilitates secure health data exchange between providers
;; Maintains HIPAA compliance and audit trails for healthcare information sharing

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-INVALID-PATIENT (err u101))
(define-constant ERR-INVALID-PROVIDER (err u102))
(define-constant ERR-NO-CONSENT (err u103))
(define-constant ERR-EXPIRED-CONSENT (err u104))
(define-constant ERR-INVALID-DATA-TYPE (err u105))
(define-constant ERR-ALREADY-EXISTS (err u106))
(define-constant ERR-NOT-FOUND (err u107))
(define-constant ERR-EMERGENCY-ONLY (err u108))

;; Data Variables
(define-data-var next-exchange-id uint u1)
(define-data-var next-patient-id uint u1)
(define-data-var emergency-access-enabled bool true)
(define-data-var audit-retention-period uint u262800) ;; ~5 years in blocks

;; Data Maps
(define-map patient-records
  { patient-id: uint }
  {
    patient-principal: principal,
    medical-record-number: (string-ascii 50),
    active: bool,
    emergency-contact: (optional principal),
    created-at: uint,
    last-updated: uint
  }
)

(define-map healthcare-providers
  { provider-id: (string-ascii 100) }
  {
    provider-principal: principal,
    name: (string-ascii 200),
    npi-number: (string-ascii 20),
    specialty: (string-ascii 100),
    verified: bool,
    license-number: (string-ascii 50),
    authorized: bool,
    created-at: uint
  }
)

(define-map health-data-records
  { patient-id: uint, data-id: uint }
  {
    data-type: (string-ascii 50),
    data-hash: (buff 32),
    provider-id: (string-ascii 100),
    encrypted-data: (buff 1024),
    metadata: (string-ascii 500),
    created-at: uint,
    access-level: (string-ascii 20),
    retention-date: uint
  }
)

(define-map data-exchange-log
  { exchange-id: uint }
  {
    patient-id: uint,
    requesting-provider: (string-ascii 100),
    data-owner-provider: (string-ascii 100),
    data-types: (list 10 (string-ascii 50)),
    access-granted: bool,
    consent-id: (optional uint),
    emergency-access: bool,
    timestamp: uint,
    ip-address: (optional (string-ascii 50)),
    audit-trail: (string-ascii 200)
  }
)

(define-map provider-authorizations
  { provider-id: (string-ascii 100), authorized-by: principal }
  {
    authorization-level: (string-ascii 30),
    specialties: (list 5 (string-ascii 50)),
    expiration-date: uint,
    authorized-at: uint
  }
)

(define-map emergency-access-log
  { patient-id: uint, access-id: uint }
  {
    accessing-provider: (string-ascii 100),
    emergency-type: (string-ascii 50),
    data-accessed: (list 10 (string-ascii 50)),
    justification: (string-ascii 300),
    timestamp: uint,
    post-consent-verified: bool
  }
)

;; Authorization Functions
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-patient-owner (patient-id uint))
  (match (map-get? patient-records {patient-id: patient-id})
    record (is-eq tx-sender (get patient-principal record))
    false
  )
)

(define-private (is-authorized-provider (provider-id (string-ascii 100)))
  (match (map-get? healthcare-providers {provider-id: provider-id})
    provider
      (and
        (is-eq tx-sender (get provider-principal provider))
        (get authorized provider)
        (get verified provider)
      )
    false
  )
)

;; Patient Management Functions
(define-public (register-patient (medical-record-number (string-ascii 50)) (emergency-contact (optional principal)))
  (let
    (
      (patient-id (var-get next-patient-id))
    )
    (asserts! (is-none (map-get? patient-records {patient-id: patient-id})) ERR-ALREADY-EXISTS)
    (map-set patient-records
      {patient-id: patient-id}
      {
        patient-principal: tx-sender,
        medical-record-number: medical-record-number,
        active: true,
        emergency-contact: emergency-contact,
        created-at: block-height,
        last-updated: block-height
      }
    )
    (var-set next-patient-id (+ patient-id u1))
    (ok patient-id)
  )
)

(define-public (update-emergency-contact (patient-id uint) (emergency-contact (optional principal)))
  (let
    (
      (patient-record (unwrap! (map-get? patient-records {patient-id: patient-id}) ERR-INVALID-PATIENT))
    )
    (asserts! (is-patient-owner patient-id) ERR-UNAUTHORIZED)
    (ok (map-set patient-records
      {patient-id: patient-id}
      (merge patient-record {
        emergency-contact: emergency-contact,
        last-updated: block-height
      })
    ))
  )
)

;; Healthcare Provider Management
(define-public (register-healthcare-provider
  (provider-id (string-ascii 100))
  (name (string-ascii 200))
  (npi-number (string-ascii 20))
  (specialty (string-ascii 100))
  (license-number (string-ascii 50))
  )
  (begin
    (asserts! (is-none (map-get? healthcare-providers {provider-id: provider-id})) ERR-ALREADY-EXISTS)
    (ok (map-set healthcare-providers
      {provider-id: provider-id}
      {
        provider-principal: tx-sender,
        name: name,
        npi-number: npi-number,
        specialty: specialty,
        verified: false,
        license-number: license-number,
        authorized: false,
        created-at: block-height
      }
    ))
  )
)

(define-public (verify-healthcare-provider (provider-id (string-ascii 100)))
  (let
    (
      (provider (unwrap! (map-get? healthcare-providers {provider-id: provider-id}) ERR-INVALID-PROVIDER))
    )
    (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
    (ok (map-set healthcare-providers
      {provider-id: provider-id}
      (merge provider {
        verified: true,
        authorized: true
      })
    ))
  )
)

;; Health Data Management
(define-public (store-health-data
  (patient-id uint)
  (data-id uint)
  (data-type (string-ascii 50))
  (data-hash (buff 32))
  (provider-id (string-ascii 100))
  (encrypted-data (buff 1024))
  (metadata (string-ascii 500))
  (access-level (string-ascii 20))
  )
  (begin
    (asserts! (is-authorized-provider provider-id) ERR-UNAUTHORIZED)
    (asserts! (is-some (map-get? patient-records {patient-id: patient-id})) ERR-INVALID-PATIENT)
    (asserts! (is-none (map-get? health-data-records {patient-id: patient-id, data-id: data-id})) ERR-ALREADY-EXISTS)
    
    (ok (map-set health-data-records
      {patient-id: patient-id, data-id: data-id}
      {
        data-type: data-type,
        data-hash: data-hash,
        provider-id: provider-id,
        encrypted-data: encrypted-data,
        metadata: metadata,
        created-at: block-height,
        access-level: access-level,
        retention-date: (+ block-height (var-get audit-retention-period))
      }
    ))
  )
)

;; Data Exchange Functions
(define-public (request-patient-data
  (patient-id uint)
  (requesting-provider-id (string-ascii 100))
  (data-types (list 10 (string-ascii 50)))
  (purpose (string-ascii 200))
  (emergency bool)
  )
  (let
    (
      (exchange-id (var-get next-exchange-id))
      (patient-record (unwrap! (map-get? patient-records {patient-id: patient-id}) ERR-INVALID-PATIENT))
    )
    (asserts! (is-authorized-provider requesting-provider-id) ERR-UNAUTHORIZED)
    
    ;; Log the data request
    (map-set data-exchange-log
      {exchange-id: exchange-id}
      {
        patient-id: patient-id,
        requesting-provider: requesting-provider-id,
        data-owner-provider: "",
        data-types: data-types,
        access-granted: emergency, ;; Auto-grant for emergency
        consent-id: none,
        emergency-access: emergency,
        timestamp: block-height,
        ip-address: none,
        audit-trail: purpose
      }
    )
    
    (var-set next-exchange-id (+ exchange-id u1))
    
    (if emergency
      (log-emergency-access patient-id requesting-provider-id data-types purpose)
      (ok exchange-id)
    )
  )
)

(define-private (log-emergency-access
  (patient-id uint)
  (provider-id (string-ascii 100))
  (data-types (list 10 (string-ascii 50)))
  (justification (string-ascii 200))
  )
  (let
    (
      (access-id (+ (var-get next-exchange-id) u1000)) ;; Offset for emergency IDs
    )
    (map-set emergency-access-log
      {patient-id: patient-id, access-id: access-id}
      {
        accessing-provider: provider-id,
        emergency-type: "critical-care",
        data-accessed: data-types,
        justification: justification,
        timestamp: block-height,
        post-consent-verified: false
      }
    )
    (ok access-id)
  )
)

(define-public (verify-post-emergency-consent (patient-id uint) (access-id uint))
  (let
    (
      (emergency-record (unwrap! (map-get? emergency-access-log {patient-id: patient-id, access-id: access-id}) ERR-NOT-FOUND))
    )
    (asserts! (is-patient-owner patient-id) ERR-UNAUTHORIZED)
    (ok (map-set emergency-access-log
      {patient-id: patient-id, access-id: access-id}
      (merge emergency-record {
        post-consent-verified: true
      })
    ))
  )
)

;; Data Access Functions
(define-public (access-health-data
  (patient-id uint)
  (data-id uint)
  (requesting-provider-id (string-ascii 100))
  (consent-id (optional uint))
  )
  (let
    (
      (health-data (unwrap! (map-get? health-data-records {patient-id: patient-id, data-id: data-id}) ERR-NOT-FOUND))
      (exchange-id (var-get next-exchange-id))
    )
    (asserts! (is-authorized-provider requesting-provider-id) ERR-UNAUTHORIZED)
    
    ;; Log data access
    (map-set data-exchange-log
      {exchange-id: exchange-id}
      {
        patient-id: patient-id,
        requesting-provider: requesting-provider-id,
        data-owner-provider: (get provider-id health-data),
        data-types: (list (get data-type health-data)),
        access-granted: true,
        consent-id: consent-id,
        emergency-access: false,
        timestamp: block-height,
        ip-address: none,
        audit-trail: "Data accessed via consent"
      }
    )
    
    (var-set next-exchange-id (+ exchange-id u1))
    (ok (get encrypted-data health-data))
  )
)

;; Query Functions
(define-read-only (get-patient-record (patient-id uint))
  (map-get? patient-records {patient-id: patient-id})
)

(define-read-only (get-healthcare-provider (provider-id (string-ascii 100)))
  (map-get? healthcare-providers {provider-id: provider-id})
)

(define-read-only (get-health-data-record (patient-id uint) (data-id uint))
  (map-get? health-data-records {patient-id: patient-id, data-id: data-id})
)

(define-read-only (get-exchange-log (exchange-id uint))
  (map-get? data-exchange-log {exchange-id: exchange-id})
)

(define-read-only (get-emergency-access-log (patient-id uint) (access-id uint))
  (map-get? emergency-access-log {patient-id: patient-id, access-id: access-id})
)

(define-read-only (get-provider-verification-status (provider-id (string-ascii 100)))
  (match (map-get? healthcare-providers {provider-id: provider-id})
    provider
      {
        verified: (get verified provider),
        authorized: (get authorized provider),
        specialty: (get specialty provider)
      }
    {
      verified: false,
      authorized: false,
      specialty: ""
    }
  )
)

(define-read-only (get-patient-data-summary (patient-id uint))
  (match (map-get? patient-records {patient-id: patient-id})
    patient
      {
        active: (get active patient),
        created-at: (get created-at patient),
        last-updated: (get last-updated patient),
        has-emergency-contact: (is-some (get emergency-contact patient))
      }
    {
      active: false,
      created-at: u0,
      last-updated: u0,
      has-emergency-contact: false
    }
  )
)

;; Administrative Functions
(define-public (set-emergency-access (enabled bool))
  (begin
    (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
    (ok (var-set emergency-access-enabled enabled))
  )
)

(define-public (set-audit-retention-period (new-period uint))
  (begin
    (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
    (ok (var-set audit-retention-period new-period))
  )
)

(define-public (deactivate-patient (patient-id uint))
  (let
    (
      (patient-record (unwrap! (map-get? patient-records {patient-id: patient-id}) ERR-INVALID-PATIENT))
    )
    (asserts! (is-patient-owner patient-id) ERR-UNAUTHORIZED)
    (ok (map-set patient-records
      {patient-id: patient-id}
      (merge patient-record {
        active: false,
        last-updated: block-height
      })
    ))
  )
)

(define-read-only (get-contract-info)
  {
    owner: CONTRACT-OWNER,
    next-exchange-id: (var-get next-exchange-id),
    next-patient-id: (var-get next-patient-id),
    emergency-access-enabled: (var-get emergency-access-enabled),
    audit-retention-period: (var-get audit-retention-period)
  }
)


;; title: data-exchange
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

