;; title: record-authentication-contract
;; version: 1.0.0
;; summary: Smart contract to authenticate and migrate student data across universities
;; description: This contract manages the cryptographic authentication of student academic records,
;;              enables secure data migration between institutions, and maintains a complete audit trail.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u200))
(define-constant err-already-exists (err u201))
(define-constant err-not-found (err u202))
(define-constant err-invalid-hash (err u203))
(define-constant err-record-locked (err u204))
(define-constant err-invalid-institution (err u205))
(define-constant err-migration-failed (err u206))
(define-constant err-verification-failed (err u207))

;; Record Status Constants
(define-constant record-status-active u1)
(define-constant record-status-migrated u2)
(define-constant record-status-archived u3)
(define-constant record-status-locked u4)

;; Data Variables
(define-data-var record-nonce uint u0)
(define-data-var total-records-authenticated uint u0)
(define-data-var total-migrations-completed uint u0)
(define-data-var total-verifications uint u0)

;; Data Maps

;; Map to store authenticated student records
(define-map student-records
    { record-id: uint }
    {
        student-id: (string-ascii 50),
        student-name: (string-ascii 100),
        current-institution: principal,
        previous-institution: (optional principal),
        record-hash: (buff 32),
        gpa: uint,
        total-credits: uint,
        major: (string-ascii 100),
        enrollment-date: uint,
        graduation-date: (optional uint),
        status: uint,
        is-verified: bool,
        verification-timestamp: (optional uint),
        last-updated: uint
    }
)

;; Map to track record authentication by student ID
(define-map student-record-lookup
    { student-id: (string-ascii 50) }
    { record-id: uint }
)

;; Map to track institutional access permissions
(define-map institution-permissions
    { institution: principal }
    {
        institution-name: (string-ascii 100),
        can-authenticate: bool,
        can-migrate: bool,
        can-verify: bool,
        is-active: bool,
        total-records-created: uint,
        total-migrations: uint
    }
)

;; Map to track migration history
(define-map migration-history
    { migration-id: uint }
    {
        record-id: uint,
        student-id: (string-ascii 50),
        from-institution: principal,
        to-institution: principal,
        migration-timestamp: uint,
        data-hash: (buff 32),
        verified-by: (optional principal)
    }
)

;; Map to track migration count
(define-map migration-counter
    { key: (string-ascii 10) }
    { count: uint }
)

;; Map to track audit trail
(define-map audit-trail
    { audit-id: uint }
    {
        record-id: uint,
        action: (string-ascii 50),
        performed-by: principal,
        timestamp: uint,
        details: (string-ascii 200)
    }
)

(define-data-var audit-nonce uint u0)

;; Public Functions

;; Register an institution with permissions
(define-public (register-institution 
    (institution principal) 
    (name (string-ascii 100))
    (can-auth bool)
    (can-mig bool)
    (can-ver bool))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-not-authorized)
        (asserts! (is-none (map-get? institution-permissions { institution: institution })) err-already-exists)
        (ok (map-set institution-permissions
            { institution: institution }
            {
                institution-name: name,
                can-authenticate: can-auth,
                can-migrate: can-mig,
                can-verify: can-ver,
                is-active: true,
                total-records-created: u0,
                total-migrations: u0
            }
        ))
    )
)

;; Authenticate a new student record
(define-public (authenticate-student-record
    (student-id (string-ascii 50))
    (student-name (string-ascii 100))
    (record-hash (buff 32))
    (gpa uint)
    (total-credits uint)
    (major (string-ascii 100))
    (enrollment-date uint))
    (let
        (
            (record-id (+ (var-get record-nonce) u1))
            (inst-perms (unwrap! (map-get? institution-permissions { institution: tx-sender }) err-not-authorized))
        )
        (asserts! (get can-authenticate inst-perms) err-not-authorized)
        (asserts! (get is-active inst-perms) err-not-authorized)
        (asserts! (is-none (map-get? student-record-lookup { student-id: student-id })) err-already-exists)
        
        ;; Create authenticated record
        (map-set student-records
            { record-id: record-id }
            {
                student-id: student-id,
                student-name: student-name,
                current-institution: tx-sender,
                previous-institution: none,
                record-hash: record-hash,
                gpa: gpa,
                total-credits: total-credits,
                major: major,
                enrollment-date: enrollment-date,
                graduation-date: none,
                status: record-status-active,
                is-verified: true,
                verification-timestamp: (some stacks-block-height),
                last-updated: stacks-block-height
            }
        )
        
        ;; Create lookup entry
        (map-set student-record-lookup
            { student-id: student-id }
            { record-id: record-id }
        )
        
        ;; Update institution stats
        (map-set institution-permissions
            { institution: tx-sender }
            (merge inst-perms { total-records-created: (+ (get total-records-created inst-perms) u1) })
        )
        
        ;; Update counters
        (var-set record-nonce record-id)
        (var-set total-records-authenticated (+ (var-get total-records-authenticated) u1))
        
        ;; Create audit entry
        (unwrap-panic (create-audit-entry record-id "AUTHENTICATE" "Record authenticated and created"))
        
        (ok record-id)
    )
)

;; Migrate student record to another institution
(define-public (migrate-student-record
    (student-id (string-ascii 50))
    (destination principal)
    (new-record-hash (buff 32)))
    (let
        (
            (lookup (unwrap! (map-get? student-record-lookup { student-id: student-id }) err-not-found))
            (record-id (get record-id lookup))
            (record (unwrap! (map-get? student-records { record-id: record-id }) err-not-found))
            (source-perms (unwrap! (map-get? institution-permissions { institution: tx-sender }) err-not-authorized))
            (dest-perms (unwrap! (map-get? institution-permissions { institution: destination }) err-invalid-institution))
            (migration-id (default-to u0 (get count (map-get? migration-counter { key: "total" }))))
        )
        (asserts! (is-eq tx-sender (get current-institution record)) err-not-authorized)
        (asserts! (get can-migrate source-perms) err-not-authorized)
        (asserts! (get is-active dest-perms) err-invalid-institution)
        (asserts! (not (is-eq (get status record) record-status-locked)) err-record-locked)
        
        ;; Create migration history entry
        (map-set migration-history
            { migration-id: (+ migration-id u1) }
            {
                record-id: record-id,
                student-id: student-id,
                from-institution: tx-sender,
                to-institution: destination,
                migration-timestamp: stacks-block-height,
                data-hash: new-record-hash,
                verified-by: none
            }
        )
        
        ;; Update migration counter
        (map-set migration-counter
            { key: "total" }
            { count: (+ migration-id u1) }
        )
        
        ;; Update record
        (map-set student-records
            { record-id: record-id }
            (merge record {
                current-institution: destination,
                previous-institution: (some tx-sender),
                record-hash: new-record-hash,
                status: record-status-migrated,
                last-updated: stacks-block-height
            })
        )
        
        ;; Update institution stats
        (map-set institution-permissions
            { institution: tx-sender }
            (merge source-perms { total-migrations: (+ (get total-migrations source-perms) u1) })
        )
        
        ;; Update counters
        (var-set total-migrations-completed (+ (var-get total-migrations-completed) u1))
        
        ;; Create audit entry
        (unwrap-panic (create-audit-entry record-id "MIGRATE" "Record migrated to new institution"))
        
        (ok true)
    )
)

;; Verify a student record
(define-public (verify-student-record (student-id (string-ascii 50)) (expected-hash (buff 32)))
    (let
        (
            (lookup (unwrap! (map-get? student-record-lookup { student-id: student-id }) err-not-found))
            (record-id (get record-id lookup))
            (record (unwrap! (map-get? student-records { record-id: record-id }) err-not-found))
            (inst-perms (unwrap! (map-get? institution-permissions { institution: tx-sender }) err-not-authorized))
        )
        (asserts! (get can-verify inst-perms) err-not-authorized)
        (asserts! (is-eq (get record-hash record) expected-hash) err-verification-failed)
        
        ;; Update verification timestamp
        (map-set student-records
            { record-id: record-id }
            (merge record {
                is-verified: true,
                verification-timestamp: (some stacks-block-height)
            })
        )
        
        ;; Update counter
        (var-set total-verifications (+ (var-get total-verifications) u1))
        
        ;; Create audit entry
        (unwrap-panic (create-audit-entry record-id "VERIFY" "Record hash verified successfully"))
        
        (ok true)
    )
)

;; Update student record (only by current institution)
(define-public (update-student-record
    (student-id (string-ascii 50))
    (new-gpa uint)
    (new-credits uint)
    (new-hash (buff 32)))
    (let
        (
            (lookup (unwrap! (map-get? student-record-lookup { student-id: student-id }) err-not-found))
            (record-id (get record-id lookup))
            (record (unwrap! (map-get? student-records { record-id: record-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get current-institution record)) err-not-authorized)
        (asserts! (not (is-eq (get status record) record-status-locked)) err-record-locked)
        
        (map-set student-records
            { record-id: record-id }
            (merge record {
                gpa: new-gpa,
                total-credits: new-credits,
                record-hash: new-hash,
                last-updated: stacks-block-height
            })
        )
        
        ;; Create audit entry
        (unwrap-panic (create-audit-entry record-id "UPDATE" "Record updated with new data"))
        
        (ok true)
    )
)

;; Lock a record (prevent modifications)
(define-public (lock-student-record (student-id (string-ascii 50)))
    (let
        (
            (lookup (unwrap! (map-get? student-record-lookup { student-id: student-id }) err-not-found))
            (record-id (get record-id lookup))
            (record (unwrap! (map-get? student-records { record-id: record-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get current-institution record)) err-not-authorized)
        
        (map-set student-records
            { record-id: record-id }
            (merge record { status: record-status-locked })
        )
        
        ;; Create audit entry
        (unwrap-panic (create-audit-entry record-id "LOCK" "Record locked for modifications"))
        
        (ok true)
    )
)

;; Read-Only Functions

;; Get student record by ID
(define-read-only (get-student-record (record-id uint))
    (map-get? student-records { record-id: record-id })
)

;; Get student record by student ID
(define-read-only (get-student-record-by-student-id (student-id (string-ascii 50)))
    (match (map-get? student-record-lookup { student-id: student-id })
        lookup (map-get? student-records { record-id: (get record-id lookup) })
        none
    )
)

;; Get institution permissions
(define-read-only (get-institution-permissions (institution principal))
    (map-get? institution-permissions { institution: institution })
)

;; Get migration history
(define-read-only (get-migration-history (migration-id uint))
    (map-get? migration-history { migration-id: migration-id })
)

;; Get audit entry
(define-read-only (get-audit-entry (audit-id uint))
    (map-get? audit-trail { audit-id: audit-id })
)

;; Get total records authenticated
(define-read-only (get-total-records-authenticated)
    (ok (var-get total-records-authenticated))
)

;; Get total migrations completed
(define-read-only (get-total-migrations-completed)
    (ok (var-get total-migrations-completed))
)

;; Get total verifications
(define-read-only (get-total-verifications)
    (ok (var-get total-verifications))
)

;; Verify record hash matches
(define-read-only (verify-record-hash (student-id (string-ascii 50)) (hash-to-verify (buff 32)))
    (match (map-get? student-record-lookup { student-id: student-id })
        lookup (match (map-get? student-records { record-id: (get record-id lookup) })
            record (ok (is-eq (get record-hash record) hash-to-verify))
            (ok false)
        )
        (ok false)
    )
)

;; Private Functions

;; Create audit trail entry
(define-private (create-audit-entry (record-id uint) (action (string-ascii 50)) (details (string-ascii 200)))
    (let
        (
            (audit-id (+ (var-get audit-nonce) u1))
        )
        (map-set audit-trail
            { audit-id: audit-id }
            {
                record-id: record-id,
                action: action,
                performed-by: tx-sender,
                timestamp: stacks-block-height,
                details: details
            }
        )
        (var-set audit-nonce audit-id)
        (ok audit-id)
    )
)

