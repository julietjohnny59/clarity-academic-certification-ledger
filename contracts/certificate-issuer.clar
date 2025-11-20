;; title: certificate-issuer
;; version: 1.0.0
;; summary: Issues, revokes, updates, and verifies academic credentials
;; description: A comprehensive academic certification system that manages student identities
;;              and their academic credentials on the blockchain

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-certificate-exists (err u102))
(define-constant err-certificate-not-found (err u103))
(define-constant err-already-revoked (err u104))
(define-constant err-student-not-found (err u105))
(define-constant err-invalid-data (err u106))
(define-constant err-student-exists (err u107))

;; Data Variables
(define-data-var certificate-id-nonce uint u0)
(define-data-var student-id-nonce uint u0)
(define-data-var total-certificates-issued uint u0)
(define-data-var total-certificates-revoked uint u0)

;; Data Maps

;; Student registry - maps student ID to student data
(define-map students
  { student-id: uint }
  {
    student-address: principal,
    full-name: (string-ascii 100),
    date-of-birth: (string-ascii 10),
    enrollment-date: uint,
    is-active: bool
  }
)

;; Certificate registry - maps certificate ID to certificate data
(define-map certificates
  { certificate-id: uint }
  {
    student-id: uint,
    institution: principal,
    degree-type: (string-ascii 50),
    field-of-study: (string-ascii 100),
    graduation-date: uint,
    gpa: uint,
    honors: (optional (string-ascii 50)),
    issue-date: uint,
    is-revoked: bool,
    revocation-reason: (optional (string-ascii 200)),
    metadata-hash: (string-ascii 64)
  }
)

;; Maps student address to their student ID
(define-map student-address-to-id
  { student-address: principal }
  { student-id: uint }
)

;; Maps student ID to list of their certificate IDs
(define-map student-certificates
  { student-id: uint }
  { certificate-ids: (list 50 uint) }
)

;; Authorized institutions that can issue certificates
(define-map authorized-institutions
  { institution: principal }
  { is-authorized: bool, institution-name: (string-ascii 100) }
)

;; Certificate update history
(define-map certificate-updates
  { certificate-id: uint, update-index: uint }
  { updated-by: principal, update-date: uint, update-notes: (string-ascii 200) }
)

;; Private Functions

(define-private (is-authorized-institution (institution principal))
  (default-to false
    (get is-authorized (map-get? authorized-institutions { institution: institution }))
  )
)

;; Public Functions

;; Register a new student
(define-public (register-student (full-name (string-ascii 100)) (date-of-birth (string-ascii 10)))
  (let
    (
      (new-student-id (+ (var-get student-id-nonce) u1))
      (student-address tx-sender)
    )
    ;; Check if student already exists
    (asserts! (is-none (map-get? student-address-to-id { student-address: student-address })) err-student-exists)
    
    ;; Register student
    (map-set students
      { student-id: new-student-id }
      {
        student-address: student-address,
        full-name: full-name,
        date-of-birth: date-of-birth,
        enrollment-date: stacks-block-height,
        is-active: true
      }
    )
    
    ;; Map address to student ID
    (map-set student-address-to-id
      { student-address: student-address }
      { student-id: new-student-id }
    )
    
    ;; Initialize empty certificate list
    (map-set student-certificates
      { student-id: new-student-id }
      { certificate-ids: (list) }
    )
    
    ;; Update nonce
    (var-set student-id-nonce new-student-id)
    
    (ok new-student-id)
  )
)

;; Authorize an institution to issue certificates (owner only)
(define-public (authorize-institution (institution principal) (institution-name (string-ascii 100)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-institutions
      { institution: institution }
      { is-authorized: true, institution-name: institution-name }
    ))
  )
)

;; Revoke institution authorization (owner only)
(define-public (revoke-institution (institution principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-institutions
      { institution: institution }
      { is-authorized: false, institution-name: "" }
    ))
  )
)

;; Issue a new certificate
(define-public (issue-certificate
    (student-id uint)
    (degree-type (string-ascii 50))
    (field-of-study (string-ascii 100))
    (graduation-date uint)
    (gpa uint)
    (honors (optional (string-ascii 50)))
    (metadata-hash (string-ascii 64))
  )
  (let
    (
      (new-cert-id (+ (var-get certificate-id-nonce) u1))
      (issuer tx-sender)
      (student-data (map-get? students { student-id: student-id }))
      (existing-certs (default-to (list) (get certificate-ids (map-get? student-certificates { student-id: student-id }))))
    )
    ;; Verify authorization
    (asserts! (is-authorized-institution issuer) err-not-authorized)
    
    ;; Verify student exists
    (asserts! (is-some student-data) err-student-not-found)
    
    ;; Verify valid GPA (0-400 representing 0.00-4.00)
    (asserts! (<= gpa u400) err-invalid-data)
    
    ;; Create certificate
    (map-set certificates
      { certificate-id: new-cert-id }
      {
        student-id: student-id,
        institution: issuer,
        degree-type: degree-type,
        field-of-study: field-of-study,
        graduation-date: graduation-date,
        gpa: gpa,
        honors: honors,
        issue-date: stacks-block-height,
        is-revoked: false,
        revocation-reason: none,
        metadata-hash: metadata-hash
      }
    )
    
    ;; Add certificate to student's list
    (map-set student-certificates
      { student-id: student-id }
      { certificate-ids: (unwrap-panic (as-max-len? (append existing-certs new-cert-id) u50)) }
    )
    
    ;; Update counters
    (var-set certificate-id-nonce new-cert-id)
    (var-set total-certificates-issued (+ (var-get total-certificates-issued) u1))
    
    (ok new-cert-id)
  )
)

;; Revoke a certificate
(define-public (revoke-certificate (certificate-id uint) (reason (string-ascii 200)))
  (let
    (
      (cert-data (map-get? certificates { certificate-id: certificate-id }))
    )
    (asserts! (is-some cert-data) err-certificate-not-found)
    
    (let
      (
        (cert (unwrap-panic cert-data))
      )
      ;; Only issuing institution can revoke
      (asserts! (is-eq tx-sender (get institution cert)) err-not-authorized)
      
      ;; Check if already revoked
      (asserts! (not (get is-revoked cert)) err-already-revoked)
      
      ;; Revoke certificate
      (map-set certificates
        { certificate-id: certificate-id }
        (merge cert { is-revoked: true, revocation-reason: (some reason) })
      )
      
      ;; Update counter
      (var-set total-certificates-revoked (+ (var-get total-certificates-revoked) u1))
      
      (ok true)
    )
  )
)

;; Update certificate metadata
(define-public (update-certificate-metadata (certificate-id uint) (new-metadata-hash (string-ascii 64)) (update-notes (string-ascii 200)))
  (let
    (
      (cert-data (map-get? certificates { certificate-id: certificate-id }))
    )
    (asserts! (is-some cert-data) err-certificate-not-found)
    
    (let
      (
        (cert (unwrap-panic cert-data))
      )
      ;; Only issuing institution can update
      (asserts! (is-eq tx-sender (get institution cert)) err-not-authorized)
      
      ;; Update metadata
      (map-set certificates
        { certificate-id: certificate-id }
        (merge cert { metadata-hash: new-metadata-hash })
      )
      
      (ok true)
    )
  )
)

;; Read-only Functions

;; Get certificate details
(define-read-only (get-certificate (certificate-id uint))
  (map-get? certificates { certificate-id: certificate-id })
)

;; Get student details
(define-read-only (get-student (student-id uint))
  (map-get? students { student-id: student-id })
)

;; Get student ID from address
(define-read-only (get-student-id-by-address (student-address principal))
  (map-get? student-address-to-id { student-address: student-address })
)

;; Get all certificates for a student
(define-read-only (get-student-certificates (student-id uint))
  (map-get? student-certificates { student-id: student-id })
)

;; Verify certificate validity
(define-read-only (verify-certificate (certificate-id uint))
  (match (map-get? certificates { certificate-id: certificate-id })
    cert-data (ok (not (get is-revoked cert-data)))
    err-certificate-not-found
  )
)

;; Check if institution is authorized
(define-read-only (is-institution-authorized (institution principal))
  (ok (is-authorized-institution institution))
)

;; Get total certificates issued
(define-read-only (get-total-certificates-issued)
  (ok (var-get total-certificates-issued))
)

;; Get total certificates revoked
(define-read-only (get-total-certificates-revoked)
  (ok (var-get total-certificates-revoked))
)

;; Get current certificate ID nonce
(define-read-only (get-certificate-nonce)
  (ok (var-get certificate-id-nonce))
)

;; Get current student ID nonce
(define-read-only (get-student-nonce)
  (ok (var-get student-id-nonce))
)

