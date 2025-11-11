;; title: transfer-request-contract
;; version: 1.0.0
;; summary: Smart contract to initiate and record verified transfer requests
;; description: This contract manages student transfer requests between educational institutions,
;;              tracking request status, approvals, and complete transfer history on-chain.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-not-authorized (err u100))
(define-constant err-already-exists (err u101))
(define-constant err-not-found (err u102))
(define-constant err-invalid-status (err u103))
(define-constant err-invalid-institution (err u104))
(define-constant err-already-processed (err u105))

;; Transfer Status Constants
(define-constant status-pending u1)
(define-constant status-approved u2)
(define-constant status-rejected u3)
(define-constant status-completed u4)
(define-constant status-cancelled u5)

;; Data Variables
(define-data-var transfer-request-nonce uint u0)
(define-data-var total-transfers-processed uint u0)
(define-data-var total-active-transfers uint u0)

;; Data Maps

;; Map to store transfer request details
(define-map transfer-requests
    { request-id: uint }
    {
        student-id: (string-ascii 50),
        student-name: (string-ascii 100),
        source-institution: principal,
        destination-institution: principal,
        request-timestamp: uint,
        status: uint,
        gpa: uint,
        credits-earned: uint,
        program: (string-ascii 100),
        approved-by: (optional principal),
        approval-timestamp: (optional uint),
        rejection-reason: (optional (string-ascii 200))
    }
)

;; Map to track institutional authorizations
(define-map authorized-institutions
    { institution: principal }
    { 
        institution-name: (string-ascii 100),
        is-active: bool,
        total-requests-sent: uint,
        total-requests-received: uint
    }
)

;; Map to track student transfer history
(define-map student-transfer-history
    { student-id: (string-ascii 50), transfer-index: uint }
    { request-id: uint }
)

;; Map to count transfers per student
(define-map student-transfer-count
    { student-id: (string-ascii 50) }
    { count: uint }
)

;; Public Functions

;; Register an authorized institution
(define-public (register-institution (institution principal) (name (string-ascii 100)))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-not-authorized)
        (asserts! (is-none (map-get? authorized-institutions { institution: institution })) err-already-exists)
        (ok (map-set authorized-institutions
            { institution: institution }
            {
                institution-name: name,
                is-active: true,
                total-requests-sent: u0,
                total-requests-received: u0
            }
        ))
    )
)

;; Submit a transfer request
(define-public (submit-transfer-request 
    (student-id (string-ascii 50))
    (student-name (string-ascii 100))
    (destination principal)
    (gpa uint)
    (credits uint)
    (program (string-ascii 100)))
    (let
        (
            (request-id (+ (var-get transfer-request-nonce) u1))
            (source-info (unwrap! (map-get? authorized-institutions { institution: tx-sender }) err-not-authorized))
            (dest-info (unwrap! (map-get? authorized-institutions { institution: destination }) err-invalid-institution))
            (transfer-count (default-to { count: u0 } (map-get? student-transfer-count { student-id: student-id })))
        )
        (asserts! (get is-active source-info) err-not-authorized)
        (asserts! (get is-active dest-info) err-invalid-institution)
        
        ;; Create transfer request
        (map-set transfer-requests
            { request-id: request-id }
            {
                student-id: student-id,
                student-name: student-name,
                source-institution: tx-sender,
                destination-institution: destination,
                request-timestamp: stacks-block-height,
                status: status-pending,
                gpa: gpa,
                credits-earned: credits,
                program: program,
                approved-by: none,
                approval-timestamp: none,
                rejection-reason: none
            }
        )
        
        ;; Update student transfer history
        (map-set student-transfer-history
            { student-id: student-id, transfer-index: (get count transfer-count) }
            { request-id: request-id }
        )
        
        ;; Update student transfer count
        (map-set student-transfer-count
            { student-id: student-id }
            { count: (+ (get count transfer-count) u1) }
        )
        
        ;; Update institution statistics
        (map-set authorized-institutions
            { institution: tx-sender }
            (merge source-info { total-requests-sent: (+ (get total-requests-sent source-info) u1) })
        )
        
        (map-set authorized-institutions
            { institution: destination }
            (merge dest-info { total-requests-received: (+ (get total-requests-received dest-info) u1) })
        )
        
        ;; Update counters
        (var-set transfer-request-nonce request-id)
        (var-set total-active-transfers (+ (var-get total-active-transfers) u1))
        
        (ok request-id)
    )
)

;; Approve a transfer request
(define-public (approve-transfer-request (request-id uint))
    (let
        (
            (request (unwrap! (map-get? transfer-requests { request-id: request-id }) err-not-found))
            (dest-institution (get destination-institution request))
        )
        (asserts! (is-eq tx-sender dest-institution) err-not-authorized)
        (asserts! (is-eq (get status request) status-pending) err-already-processed)
        
        (map-set transfer-requests
            { request-id: request-id }
            (merge request {
                status: status-approved,
                approved-by: (some tx-sender),
                approval-timestamp: (some stacks-block-height)
            })
        )
        
        (ok true)
    )
)

;; Reject a transfer request
(define-public (reject-transfer-request (request-id uint) (reason (string-ascii 200)))
    (let
        (
            (request (unwrap! (map-get? transfer-requests { request-id: request-id }) err-not-found))
            (dest-institution (get destination-institution request))
        )
        (asserts! (is-eq tx-sender dest-institution) err-not-authorized)
        (asserts! (is-eq (get status request) status-pending) err-already-processed)
        
        (map-set transfer-requests
            { request-id: request-id }
            (merge request {
                status: status-rejected,
                approved-by: (some tx-sender),
                approval-timestamp: (some stacks-block-height),
                rejection-reason: (some reason)
            })
        )
        
        (var-set total-active-transfers (- (var-get total-active-transfers) u1))
        
        (ok true)
    )
)

;; Complete a transfer
(define-public (complete-transfer (request-id uint))
    (let
        (
            (request (unwrap! (map-get? transfer-requests { request-id: request-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get destination-institution request)) err-not-authorized)
        (asserts! (is-eq (get status request) status-approved) err-invalid-status)
        
        (map-set transfer-requests
            { request-id: request-id }
            (merge request { status: status-completed })
        )
        
        (var-set total-transfers-processed (+ (var-get total-transfers-processed) u1))
        (var-set total-active-transfers (- (var-get total-active-transfers) u1))
        
        (ok true)
    )
)

;; Cancel a transfer request (only by source institution)
(define-public (cancel-transfer-request (request-id uint))
    (let
        (
            (request (unwrap! (map-get? transfer-requests { request-id: request-id }) err-not-found))
        )
        (asserts! (is-eq tx-sender (get source-institution request)) err-not-authorized)
        (asserts! (is-eq (get status request) status-pending) err-already-processed)
        
        (map-set transfer-requests
            { request-id: request-id }
            (merge request { status: status-cancelled })
        )
        
        (var-set total-active-transfers (- (var-get total-active-transfers) u1))
        
        (ok true)
    )
)

;; Read-Only Functions

;; Get transfer request details
(define-read-only (get-transfer-request (request-id uint))
    (map-get? transfer-requests { request-id: request-id })
)

;; Get institution information
(define-read-only (get-institution-info (institution principal))
    (map-get? authorized-institutions { institution: institution })
)

;; Get student transfer count
(define-read-only (get-student-transfer-count (student-id (string-ascii 50)))
    (default-to { count: u0 } (map-get? student-transfer-count { student-id: student-id }))
)

;; Get student transfer by index
(define-read-only (get-student-transfer-by-index (student-id (string-ascii 50)) (index uint))
    (map-get? student-transfer-history { student-id: student-id, transfer-index: index })
)

;; Get total transfers processed
(define-read-only (get-total-transfers-processed)
    (ok (var-get total-transfers-processed))
)

;; Get total active transfers
(define-read-only (get-total-active-transfers)
    (ok (var-get total-active-transfers))
)

;; Get current transfer request nonce
(define-read-only (get-transfer-request-nonce)
    (ok (var-get transfer-request-nonce))
)

;; Check if institution is authorized
(define-read-only (is-institution-authorized (institution principal))
    (match (map-get? authorized-institutions { institution: institution })
        inst-info (ok (get is-active inst-info))
        (ok false)
    )
)

