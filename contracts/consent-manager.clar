;; Consent Manager Contract
;; Manages patient consent for data sharing
;; Provides granular consent controls with time-limited access and audit trails

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u200))
(define-constant ERR-INVALID-PATIENT (err u201))
(define-constant ERR-INVALID-PROVIDER (err u202))
(define-constant ERR-CONSENT-NOT-FOUND (err u203))
(define-constant ERR-CONSENT-EXPIRED (err u204))
(define-constant ERR-CONSENT-REVOKED (err u205))
(define-constant ERR-INVALID-DURATION (err u206))
(define-constant ERR-ALREADY-EXISTS (err u207))
(define-constant ERR-INVALID-DATA-TYPES (err u208))

;; Constants for consent durations
(define-constant MIN-CONSENT-DURATION u144) ;; ~1 day in blocks
(define-constant MAX-CONSENT-DURATION u52560) ;; ~1 year in blocks
(define-constant EMERGENCY-CONSENT-DURATION u2160) ;; ~15 days in blocks

;; Data Variables
(define-data-var next-consent-id uint u1)
(define-data-var default-consent-duration uint u4320) ;; ~30 days
(define-data-var emergency-override-enabled bool true)

;; Data Maps
(define-map patient-consent-preferences
  { patient-id: uint }
  {
    patient-principal: principal,
    default-consent-duration: uint,
    allow-emergency-access: bool,
    require-explicit-consent: bool,
    notification-preferences: (string-ascii 100),
    created-at: uint,
    last-updated: uint
  }
)

(define-map consent-records
  { consent-id: uint }
  {
    patient-id: uint,
    provider-id: (string-ascii 100),
    data-types: (list 20 (string-ascii 50)),
    purpose: (string-ascii 200),
    granted-at: uint,
    expires-at: uint,
    status: (string-ascii 20), ;; "active", "revoked", "expired"
    access-level: (string-ascii 30), ;; "read", "write", "full"
    conditions: (string-ascii 300),
    revoked-at: (optional uint),
    revoked-reason: (optional (string-ascii 200))
  }
)

(define-map granular-permissions
  { consent-id: uint, data-type: (string-ascii 50) }
  {
    read-access: bool,
    write-access: bool,
    share-access: bool,
    retention-limit: uint,
    specific-conditions: (string-ascii 200)
  }
)

(define-map consent-usage-log
  { consent-id: uint, usage-id: uint }
  {
    provider-id: (string-ascii 100),
    data-types-accessed: (list 10 (string-ascii 50)),
    access-timestamp: uint,
    access-purpose: (string-ascii 200),
    data-returned: bool,
    ip-address: (optional (string-ascii 50))
  }
)

(define-map provider-consent-history
  { patient-id: uint, provider-id: (string-ascii 100) }
  {
    total-consents: uint,
    active-consents: uint,
    revoked-consents: uint,
    last-consent-date: uint,
    trust-score: uint, ;; 0-100 based on consent compliance
    violation-count: uint
  }
)

(define-map emergency-consent-overrides
  { patient-id: uint, override-id: uint }
  {
    provider-id: (string-ascii 100),
    emergency-type: (string-ascii 50),
    data-types-accessed: (list 10 (string-ascii 50)),
    justification: (string-ascii 300),
    timestamp: uint,
    duration: uint,
    patient-notified: bool,
    post-consent-granted: (optional bool)
  }
)

;; Authorization Functions
(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-patient (patient-id uint))
  (match (map-get? patient-consent-preferences {patient-id: patient-id})
    prefs (is-eq tx-sender (get patient-principal prefs))
    false
  )
)

;; Patient Preference Management
(define-public (set-patient-consent-preferences
  (patient-id uint)
  (default-duration uint)
  (allow-emergency bool)
  (require-explicit bool)
  (notification-prefs (string-ascii 100))
  )
  (begin
    (asserts! (>= default-duration MIN-CONSENT-DURATION) ERR-INVALID-DURATION)
    (asserts! (<= default-duration MAX-CONSENT-DURATION) ERR-INVALID-DURATION)
    (ok (map-set patient-consent-preferences
      {patient-id: patient-id}
      {
        patient-principal: tx-sender,
        default-consent-duration: default-duration,
        allow-emergency-access: allow-emergency,
        require-explicit-consent: require-explicit,
        notification-preferences: notification-prefs,
        created-at: (match (map-get? patient-consent-preferences {patient-id: patient-id})
          existing (get created-at existing)
          block-height
        ),
        last-updated: block-height
      }
    ))
  )
)

;; Consent Granting Functions
(define-public (grant-consent
  (patient-id uint)
  (provider-id (string-ascii 100))
  (data-types (list 20 (string-ascii 50)))
  (purpose (string-ascii 200))
  (duration uint)
  (access-level (string-ascii 30))
  (conditions (string-ascii 300))
  )
  (let
    (
      (consent-id (var-get next-consent-id))
      (patient-prefs (map-get? patient-consent-preferences {patient-id: patient-id}))
    )
    (asserts! (is-patient patient-id) ERR-UNAUTHORIZED)
    (asserts! (>= duration MIN-CONSENT-DURATION) ERR-INVALID-DURATION)
    (asserts! (<= duration MAX-CONSENT-DURATION) ERR-INVALID-DURATION)
    (asserts! (> (len data-types) u0) ERR-INVALID-DATA-TYPES)
    
    ;; Create consent record
    (map-set consent-records
      {consent-id: consent-id}
      {
        patient-id: patient-id,
        provider-id: provider-id,
        data-types: data-types,
        purpose: purpose,
        granted-at: block-height,
        expires-at: (+ block-height duration),
        status: "active",
        access-level: access-level,
        conditions: conditions,
        revoked-at: none,
        revoked-reason: none
      }
    )
    
    ;; Update provider history
    (update-provider-consent-history patient-id provider-id "granted")
    
    (var-set next-consent-id (+ consent-id u1))
    (ok consent-id)
  )
)

(define-public (grant-granular-consent
  (patient-id uint)
  (provider-id (string-ascii 100))
  (data-type (string-ascii 50))
  (read-access bool)
  (write-access bool)
  (share-access bool)
  (purpose (string-ascii 200))
  (duration uint)
  (retention-limit uint)
  (conditions (string-ascii 200))
  )
  (let
    (
      (consent-id (unwrap! (grant-consent patient-id provider-id (list data-type) purpose duration "granular" conditions) ERR-UNAUTHORIZED))
    )
    (ok (map-set granular-permissions
      {consent-id: consent-id, data-type: data-type}
      {
        read-access: read-access,
        write-access: write-access,
        share-access: share-access,
        retention-limit: retention-limit,
        specific-conditions: conditions
      }
    ))
  )
)

;; Consent Revocation Functions
(define-public (revoke-consent (consent-id uint) (reason (string-ascii 200)))
  (let
    (
      (consent-record (unwrap! (map-get? consent-records {consent-id: consent-id}) ERR-CONSENT-NOT-FOUND))
    )
    (asserts! (is-patient (get patient-id consent-record)) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status consent-record) "active") ERR-CONSENT-REVOKED)
    
    ;; Update consent record
    (map-set consent-records
      {consent-id: consent-id}
      (merge consent-record {
        status: "revoked",
        revoked-at: (some block-height),
        revoked-reason: (some reason)
      })
    )
    
    ;; Update provider history
    (update-provider-consent-history (get patient-id consent-record) (get provider-id consent-record) "revoked")
    (ok true)
  )
)

(define-public (revoke-all-consent-for-provider (patient-id uint) (provider-id (string-ascii 100)) (reason (string-ascii 200)))
  (begin
    (asserts! (is-patient patient-id) ERR-UNAUTHORIZED)
    ;; In a full implementation, this would iterate through all active consents
    ;; For simplicity, we'll update the provider history
    (update-provider-consent-history patient-id provider-id "bulk-revoked")
    (ok true)
  )
)

;; Consent Verification Functions
(define-read-only (verify-consent
  (consent-id uint)
  (provider-id (string-ascii 100))
  (data-type (string-ascii 50))
  (access-type (string-ascii 10))
  )
  (match (map-get? consent-records {consent-id: consent-id})
    consent
      (if (and
            (is-eq (get provider-id consent) provider-id)
            (is-eq (get status consent) "active")
            (< block-height (get expires-at consent))
            (is-some (index-of (get data-types consent) data-type))
          )
        (if (is-eq (get access-level consent) "granular")
          (verify-granular-permission consent-id data-type access-type)
          true
        )
        false
      )
    false
  )
)

(define-private (verify-granular-permission (consent-id uint) (data-type (string-ascii 50)) (access-type (string-ascii 10)))
  (match (map-get? granular-permissions {consent-id: consent-id, data-type: data-type})
    perms
      (if (is-eq access-type "read")
        (get read-access perms)
        (if (is-eq access-type "write")
          (get write-access perms)
          (if (is-eq access-type "share")
            (get share-access perms)
            false
          )
        )
      )
    false
  )
)

(define-read-only (check-consent-validity (consent-id uint))
  (match (map-get? consent-records {consent-id: consent-id})
    consent
      {
        valid: (and
          (is-eq (get status consent) "active")
          (< block-height (get expires-at consent))
        ),
        expires-at: (get expires-at consent),
        status: (get status consent),
        time-remaining: (if (< block-height (get expires-at consent))
          (some (- (get expires-at consent) block-height))
          none
        )
      }
    {
      valid: false,
      expires-at: u0,
      status: "not-found",
      time-remaining: none
    }
  )
)

;; Emergency Access Functions
(define-public (request-emergency-access
  (patient-id uint)
  (provider-id (string-ascii 100))
  (emergency-type (string-ascii 50))
  (data-types (list 10 (string-ascii 50)))
  (justification (string-ascii 300))
  )
  (let
    (
      (override-id (var-get next-consent-id)) ;; Reusing counter
      (patient-prefs (map-get? patient-consent-preferences {patient-id: patient-id}))
    )
    ;; Check if patient allows emergency access or if global override is enabled
    (asserts! (or
      (var-get emergency-override-enabled)
      (match patient-prefs
        prefs (get allow-emergency-access prefs)
        true ;; Default to allow if no preferences set
      )
    ) ERR-UNAUTHORIZED)
    
    (map-set emergency-consent-overrides
      {patient-id: patient-id, override-id: override-id}
      {
        provider-id: provider-id,
        emergency-type: emergency-type,
        data-types-accessed: data-types,
        justification: justification,
        timestamp: block-height,
        duration: EMERGENCY-CONSENT-DURATION,
        patient-notified: false, ;; Would trigger notification in full implementation
        post-consent-granted: none
      }
    )
    
    (var-set next-consent-id (+ override-id u1))
    (ok override-id)
  )
)

(define-public (respond-to-emergency-access
  (patient-id uint)
  (override-id uint)
  (approve bool)
  )
  (let
    (
      (emergency-record (unwrap! (map-get? emergency-consent-overrides {patient-id: patient-id, override-id: override-id}) ERR-CONSENT-NOT-FOUND))
    )
    (asserts! (is-patient patient-id) ERR-UNAUTHORIZED)
    (ok (map-set emergency-consent-overrides
      {patient-id: patient-id, override-id: override-id}
      (merge emergency-record {
        post-consent-granted: (some approve),
        patient-notified: true
      })
    ))
  )
)

;; Consent Usage Tracking
(define-public (log-consent-usage
  (consent-id uint)
  (provider-id (string-ascii 100))
  (data-types (list 10 (string-ascii 50)))
  (access-purpose (string-ascii 200))
  (data-returned bool)
  )
  (let
    (
      (usage-id (+ (var-get next-consent-id) u10000)) ;; Offset for usage IDs
      (consent-record (unwrap! (map-get? consent-records {consent-id: consent-id}) ERR-CONSENT-NOT-FOUND))
    )
    ;; Verify consent is still valid
    (asserts! (verify-consent consent-id provider-id (unwrap-panic (element-at data-types u0)) "read") ERR-CONSENT-EXPIRED)
    
    (ok (map-set consent-usage-log
      {consent-id: consent-id, usage-id: usage-id}
      {
        provider-id: provider-id,
        data-types-accessed: data-types,
        access-timestamp: block-height,
        access-purpose: access-purpose,
        data-returned: data-returned,
        ip-address: none ;; Would be populated in full implementation
      }
    ))
  )
)

;; Provider History Management
(define-private (update-provider-consent-history (patient-id uint) (provider-id (string-ascii 100)) (action (string-ascii 20)))
  (let
    (
      (existing-history (default-to
        {
          total-consents: u0,
          active-consents: u0,
          revoked-consents: u0,
          last-consent-date: u0,
          trust-score: u100,
          violation-count: u0
        }
        (map-get? provider-consent-history {patient-id: patient-id, provider-id: provider-id})
      ))
      (new-history
        (if (is-eq action "granted")
          (merge existing-history {
            total-consents: (+ (get total-consents existing-history) u1),
            active-consents: (+ (get active-consents existing-history) u1),
            last-consent-date: block-height
          })
          (if (is-eq action "revoked")
            (merge existing-history {
              active-consents: (if (> (get active-consents existing-history) u0)
                (- (get active-consents existing-history) u1)
                u0
              ),
              revoked-consents: (+ (get revoked-consents existing-history) u1),
              trust-score: (if (> (get trust-score existing-history) u10)
                (- (get trust-score existing-history) u10)
                u0
              )
            })
            existing-history
          )
        )
      )
    )
    (map-set provider-consent-history
      {patient-id: patient-id, provider-id: provider-id}
      new-history
    )
  )
)

;; Query Functions
(define-read-only (get-patient-preferences (patient-id uint))
  (map-get? patient-consent-preferences {patient-id: patient-id})
)

(define-read-only (get-consent-record (consent-id uint))
  (map-get? consent-records {consent-id: consent-id})
)

(define-read-only (get-granular-permissions (consent-id uint) (data-type (string-ascii 50)))
  (map-get? granular-permissions {consent-id: consent-id, data-type: data-type})
)

(define-read-only (get-consent-usage-log (consent-id uint) (usage-id uint))
  (map-get? consent-usage-log {consent-id: consent-id, usage-id: usage-id})
)

(define-read-only (get-provider-history (patient-id uint) (provider-id (string-ascii 100)))
  (map-get? provider-consent-history {patient-id: patient-id, provider-id: provider-id})
)

(define-read-only (get-emergency-override (patient-id uint) (override-id uint))
  (map-get? emergency-consent-overrides {patient-id: patient-id, override-id: override-id})
)

(define-read-only (get-active-consents-summary (patient-id uint))
  ;; In a full implementation, this would aggregate all active consents for the patient
  ;; For now, return basic info
  {
    patient-id: patient-id,
    has-preferences: (is-some (map-get? patient-consent-preferences {patient-id: patient-id})),
    emergency-access-allowed: (match (map-get? patient-consent-preferences {patient-id: patient-id})
      prefs (get allow-emergency-access prefs)
      true
    )
  }
)

;; Administrative Functions
(define-public (set-emergency-override (enabled bool))
  (begin
    (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
    (ok (var-set emergency-override-enabled enabled))
  )
)

(define-public (set-default-consent-duration (new-duration uint))
  (begin
    (asserts! (is-contract-owner) ERR-UNAUTHORIZED)
    (asserts! (>= new-duration MIN-CONSENT-DURATION) ERR-INVALID-DURATION)
    (asserts! (<= new-duration MAX-CONSENT-DURATION) ERR-INVALID-DURATION)
    (ok (var-set default-consent-duration new-duration))
  )
)

(define-read-only (get-contract-info)
  {
    owner: CONTRACT-OWNER,
    next-consent-id: (var-get next-consent-id),
    default-consent-duration: (var-get default-consent-duration),
    emergency-override-enabled: (var-get emergency-override-enabled),
    min-consent-duration: MIN-CONSENT-DURATION,
    max-consent-duration: MAX-CONSENT-DURATION
  }
)


;; title: consent-manager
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

