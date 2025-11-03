;; fleet-verifier
;; Verifies claims and signatures related to fleet.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-invalid-signature (err u102))
(define-constant err-claim-not-found (err u103))
(define-constant err-claim-expired (err u104))
(define-constant err-claim-already-verified (err u105))
(define-constant err-invalid-claim-id (err u106))
(define-constant err-invalid-hash (err u107))
(define-constant err-verifier-not-registered (err u108))
(define-constant err-already-registered (err u109))
(define-constant err-paused (err u110))

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var next-claim-id uint u1)
(define-data-var total-claims-verified uint u0)
(define-data-var min-verifier-stake uint u1000000) ;; 1 STX minimum

;; Data Maps
(define-map claims
  uint
  {
    claimant: principal,
    verifier: (optional principal),
    claim-hash: (buff 32),
    signature: (buff 65),
    verified: bool,
    verification-time: (optional uint),
    created-at: uint,
    expires-at: uint,
    claim-type: (string-ascii 64),
    metadata: (string-ascii 256)
  }
)

(define-map registered-verifiers
  principal
  {
    stake-amount: uint,
    total-verifications: uint,
    registered-at: uint,
    active: bool,
    reputation-score: uint
  }
)

(define-map verifier-stakes { verifier: principal } uint)
(define-map claim-verifications { claim-id: uint, verifier: principal } bool)
(define-map signature-registry (buff 65) bool)
(define-map hash-registry (buff 32) uint) ;; maps hash to claim-id

;; Authorization Functions
(define-read-only (is-contract-owner (caller principal))
  (is-eq caller contract-owner)
)

(define-read-only (is-registered-verifier (verifier principal))
  (match (map-get? registered-verifiers verifier)
    verifier-info (get active verifier-info)
    false
  )
)

;; Admin Functions
(define-public (set-contract-paused (paused bool))
  (begin
    (asserts! (is-contract-owner tx-sender) err-owner-only)
    (ok (var-set contract-paused paused))
  )
)

(define-public (set-min-verifier-stake (new-stake uint))
  (begin
    (asserts! (is-contract-owner tx-sender) err-owner-only)
    (ok (var-set min-verifier-stake new-stake))
  )
)

;; Verifier Registration
(define-public (register-verifier (stake-amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (>= stake-amount (var-get min-verifier-stake)) err-not-authorized)
    (asserts! (is-none (map-get? registered-verifiers tx-sender)) err-already-registered)
    
    (map-set registered-verifiers tx-sender {
      stake-amount: stake-amount,
      total-verifications: u0,
      registered-at: stacks-block-height,
      active: true,
      reputation-score: u100
    })
    
    (map-set verifier-stakes { verifier: tx-sender } stake-amount)
    (ok true)
  )
)

(define-public (deactivate-verifier)
  (let
    (
      (verifier-info (unwrap! (map-get? registered-verifiers tx-sender) err-verifier-not-registered))
    )
    (map-set registered-verifiers tx-sender 
      (merge verifier-info { active: false })
    )
    (ok true)
  )
)

(define-public (reactivate-verifier)
  (let
    (
      (verifier-info (unwrap! (map-get? registered-verifiers tx-sender) err-verifier-not-registered))
    )
    (asserts! (not (get active verifier-info)) err-already-registered)
    (map-set registered-verifiers tx-sender 
      (merge verifier-info { active: true })
    )
    (ok true)
  )
)

;; Read-Only Functions
(define-read-only (get-claim-details (claim-id uint))
  (map-get? claims claim-id)
)

(define-read-only (get-verifier-info (verifier principal))
  (map-get? registered-verifiers verifier)
)

(define-read-only (get-verifier-stake (verifier principal))
  (default-to u0 (map-get? verifier-stakes { verifier: verifier }))
)

(define-read-only (get-total-claims-verified)
  (var-get total-claims-verified)
)

(define-read-only (is-claim-verified (claim-id uint))
  (match (map-get? claims claim-id)
    claim-info (get verified claim-info)
    false
  )
)

(define-read-only (is-signature-used (signature (buff 65)))
  (default-to false (map-get? signature-registry signature))
)

(define-read-only (get-claim-by-hash (claim-hash (buff 32)))
  (map-get? hash-registry claim-hash)
)

(define-read-only (has-verifier-verified-claim (claim-id uint) (verifier principal))
  (default-to false (map-get? claim-verifications { claim-id: claim-id, verifier: verifier }))
)

;; Core Verification Functions
(define-public (submit-claim
    (claim-hash (buff 32))
    (signature (buff 65))
    (expires-at uint)
    (claim-type (string-ascii 64))
    (metadata (string-ascii 256))
  )
  (let
    (
      (claim-id (var-get next-claim-id))
      (current-height stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (> expires-at current-height) err-claim-expired)
    (asserts! (is-none (map-get? signature-registry signature)) err-invalid-signature)
    (asserts! (is-none (map-get? hash-registry claim-hash)) err-invalid-hash)
    
    (map-set claims claim-id {
      claimant: tx-sender,
      verifier: none,
      claim-hash: claim-hash,
      signature: signature,
      verified: false,
      verification-time: none,
      created-at: current-height,
      expires-at: expires-at,
      claim-type: claim-type,
      metadata: metadata
    })
    
    (map-set signature-registry signature true)
    (map-set hash-registry claim-hash claim-id)
    (var-set next-claim-id (+ claim-id u1))
    
    (ok claim-id)
  )
)

(define-public (verify-claim (claim-id uint))
  (let
    (
      (claim (unwrap! (map-get? claims claim-id) err-claim-not-found))
      (verifier-info (unwrap! (map-get? registered-verifiers tx-sender) err-verifier-not-registered))
      (current-height stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (get active verifier-info) err-not-authorized)
    (asserts! (not (get verified claim)) err-claim-already-verified)
    (asserts! (<= current-height (get expires-at claim)) err-claim-expired)
    
    ;; Update claim with verification
    (map-set claims claim-id 
      (merge claim {
        verified: true,
        verifier: (some tx-sender),
        verification-time: (some current-height)
      })
    )
    
    ;; Update verifier stats
    (map-set registered-verifiers tx-sender
      (merge verifier-info {
        total-verifications: (+ (get total-verifications verifier-info) u1),
        reputation-score: (+ (get reputation-score verifier-info) u1)
      })
    )
    
    ;; Record verification
    (map-set claim-verifications 
      { claim-id: claim-id, verifier: tx-sender }
      true
    )
    
    (var-set total-claims-verified (+ (var-get total-claims-verified) u1))
    (ok true)
  )
)

(define-public (verify-signature
    (claim-id uint)
    (message-hash (buff 32))
    (signature (buff 65))
    (public-key (buff 33))
  )
  (let
    (
      (claim (unwrap! (map-get? claims claim-id) err-claim-not-found))
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (is-eq (get signature claim) signature) err-invalid-signature)
    (asserts! (is-eq (get claim-hash claim) message-hash) err-invalid-hash)
    
    ;; In a real implementation, we would use secp256k1-verify here
    ;; For now, we validate the signature matches the stored one
    (ok true)
  )
)

;; Batch Verification
(define-public (batch-verify-claims (claim-ids (list 20 uint)))
  (begin
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (is-registered-verifier tx-sender) err-verifier-not-registered)
    (ok (map verify-claim-internal claim-ids))
  )
)

(define-private (verify-claim-internal (claim-id uint))
  (match (verify-claim claim-id)
    success true
    error false
  )
)

;; Challenge and Dispute Functions
(define-public (challenge-verification (claim-id uint) (reason (string-ascii 256)))
  (let
    (
      (claim (unwrap! (map-get? claims claim-id) err-claim-not-found))
    )
    (asserts! (not (var-get contract-paused)) err-paused)
    (asserts! (get verified claim) err-claim-not-found)
    (asserts! (is-registered-verifier tx-sender) err-verifier-not-registered)
    
    ;; In production, this would trigger a dispute resolution process
    (ok true)
  )
)

;; Update Reputation
(define-public (update-verifier-reputation (verifier principal) (score-delta int))
  (let
    (
      (verifier-info (unwrap! (map-get? registered-verifiers verifier) err-verifier-not-registered))
      (current-score (get reputation-score verifier-info))
      (new-score (if (>= score-delta 0)
        (+ current-score (to-uint score-delta))
        (if (>= current-score (to-uint (* score-delta -1)))
          (- current-score (to-uint (* score-delta -1)))
          u0
        )
      ))
    )
    (asserts! (is-contract-owner tx-sender) err-owner-only)
    
    (map-set registered-verifiers verifier
      (merge verifier-info { reputation-score: new-score })
    )
    (ok new-score)
  )
)

;; title: fleet-verifier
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

