;; Decentralized Governance DAO - Core Contract
;; Manages proposal lifecycle, token-weighted voting, and automated execution

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-INSUFFICIENT-BALANCE (err u101))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u102))
(define-constant ERR-VOTING-PERIOD-ENDED (err u103))
(define-constant ERR-VOTING-PERIOD-ACTIVE (err u104))
(define-constant ERR-ALREADY-VOTED (err u105))
(define-constant ERR-INSUFFICIENT-STAKE (err u106))
(define-constant ERR-PROPOSAL-EXECUTED (err u107))
(define-constant ERR-QUORUM-NOT-MET (err u108))
(define-constant ERR-PROPOSAL-REJECTED (err u109))
(define-constant ERR-EXECUTION-DELAY-ACTIVE (err u110))
(define-constant ERR-MEMBER-NOT-FOUND (err u111))
(define-constant ERR-INVALID-VOTING-PERIOD (err u112))

;; Configuration constants
(define-constant MIN-STAKE u1000000) ;; 1 STX minimum stake
(define-constant PROPOSAL-THRESHOLD u500000) ;; 0.5 STX to create proposal
(define-constant QUORUM-PERCENTAGE u20) ;; 20% quorum requirement
(define-constant VOTING-PERIOD u1008) ;; ~1 week in blocks
(define-constant EXECUTION-DELAY u144) ;; ~1 day in blocks
(define-constant VOTING-POWER-DECAY-RATE u5) ;; 5% decay per period

;; Data structures
(define-map dao-members 
  principal 
  {
    stake: uint,
    join-height: uint,
    voting-power: uint,
    proposals-created: uint,
    votes-cast: uint,
    last-activity: uint,
    role: (string-ascii 20)
  }
)

(define-map proposals
  uint
  {
    proposer: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    proposal-type: (string-ascii 20),
    voting-start: uint,
    voting-end: uint,
    yes-votes: uint,
    no-votes: uint,
    total-votes: uint,
    quorum-met: bool,
    executed: bool,
    execution-height: uint,
    treasury-amount: uint,
    recipient: (optional principal)
  }
)

(define-map member-votes
  {proposal-id: uint, voter: principal}
  {
    vote: bool,
    weight: uint,
    timestamp: uint
  }
)

(define-map proposal-categories
  (string-ascii 20)
  {
    quorum-threshold: uint,
    approval-threshold: uint,
    voting-period: uint
  }
)

;; Data variables
(define-data-var next-proposal-id uint u1)
(define-data-var total-members uint u0)
(define-data-var total-stake uint u0)
(define-data-var treasury-balance uint u0)
(define-data-var dao-active bool true)

;; Initialize proposal categories
(map-set proposal-categories "standard" 
  {quorum-threshold: u20, approval-threshold: u50, voting-period: u1008})
(map-set proposal-categories "treasury" 
  {quorum-threshold: u30, approval-threshold: u60, voting-period: u1440})
(map-set proposal-categories "governance" 
  {quorum-threshold: u40, approval-threshold: u70, voting-period: u2016})

;; Helper functions first to avoid interdependency

;; Helper function for power calculation
(define-private (simple-power (base uint) (exp uint))
  (if (is-eq exp u0)
    u1
    (if (is-eq exp u1)
      base
      (if (is-eq exp u2)
        (* base base)
        (if (is-eq exp u3)
          (* base (* base base))
          (* base (* base (* base base))) ;; max exp of 4 for practical purposes
        )
      )
    )
  )
)

;; Calculate current voting power with decay - simplified
(define-private (get-voting-weight (stake uint) (last-activity uint))
  (let (
    (periods-inactive (/ (- stacks-block-height last-activity) VOTING-PERIOD))
    (decay-periods (if (> periods-inactive u4) u4 periods-inactive)) ;; max 4 periods decay
    (decay-factor (simple-power u95 decay-periods)) ;; 5% decay per period
  )
    (/ (* stake decay-factor) u100)
  )
)

;; Public functions

;; Join DAO as a member with required stake
(define-public (join-dao (stake-amount uint) (member-role (string-ascii 20)))
  (let ((caller tx-sender))
    (asserts! (>= stake-amount MIN-STAKE) ERR-INSUFFICIENT-STAKE)
    (asserts! (is-none (map-get? dao-members caller)) ERR-UNAUTHORIZED)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-amount caller (as-contract tx-sender)))
    
    ;; Add member
    (map-set dao-members caller {
      stake: stake-amount,
      join-height: stacks-block-height,
      voting-power: stake-amount,
      proposals-created: u0,
      votes-cast: u0,
      last-activity: stacks-block-height,
      role: member-role
    })
    
    ;; Update totals
    (var-set total-members (+ (var-get total-members) u1))
    (var-set total-stake (+ (var-get total-stake) stake-amount))
    
    (ok true)
  )
)

;; Create a new governance proposal
(define-public (create-proposal 
  (title (string-ascii 100))
  (description (string-ascii 500))
  (proposal-type (string-ascii 20))
  (treasury-amount uint)
  (recipient (optional principal))
)
  (let (
    (caller tx-sender)
    (proposal-id (var-get next-proposal-id))
    (member-data (unwrap! (map-get? dao-members caller) ERR-MEMBER-NOT-FOUND))
    (category (unwrap! (map-get? proposal-categories proposal-type) ERR-UNAUTHORIZED))
    (voting-period (get voting-period category))
  )
    (asserts! (>= (get stake member-data) PROPOSAL-THRESHOLD) ERR-INSUFFICIENT-STAKE)
    (asserts! (var-get dao-active) ERR-UNAUTHORIZED)
    (asserts! (> voting-period u0) ERR-INVALID-VOTING-PERIOD)
    
    ;; Create proposal
    (map-set proposals proposal-id {
      proposer: caller,
      title: title,
      description: description,
      proposal-type: proposal-type,
      voting-start: stacks-block-height,
      voting-end: (+ stacks-block-height voting-period),
      yes-votes: u0,
      no-votes: u0,
      total-votes: u0,
      quorum-met: false,
      executed: false,
      execution-height: u0,
      treasury-amount: treasury-amount,
      recipient: recipient
    })
    
    ;; Update member stats
    (map-set dao-members caller (merge member-data {
      proposals-created: (+ (get proposals-created member-data) u1),
      last-activity: stacks-block-height
    }))
    
    ;; Increment proposal ID
    (var-set next-proposal-id (+ proposal-id u1))
    
    (ok proposal-id)
  )
)

;; Cast vote on a proposal
(define-public (cast-vote (proposal-id uint) (vote bool))
  (let (
    (caller tx-sender)
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
    (member-data (unwrap! (map-get? dao-members caller) ERR-MEMBER-NOT-FOUND))
    (voting-weight (get-voting-weight (get stake member-data) (get last-activity member-data)))
  )
    (asserts! (< stacks-block-height (get voting-end proposal)) ERR-VOTING-PERIOD-ENDED)
    (asserts! (is-none (map-get? member-votes {proposal-id: proposal-id, voter: caller})) ERR-ALREADY-VOTED)
    
    ;; Record vote
    (map-set member-votes {proposal-id: proposal-id, voter: caller} {
      vote: vote,
      weight: voting-weight,
      timestamp: stacks-block-height
    })
    
    ;; Update proposal vote counts
    (if vote
      (map-set proposals proposal-id (merge proposal {
        yes-votes: (+ (get yes-votes proposal) voting-weight),
        total-votes: (+ (get total-votes proposal) voting-weight)
      }))
      (map-set proposals proposal-id (merge proposal {
        no-votes: (+ (get no-votes proposal) voting-weight),
        total-votes: (+ (get total-votes proposal) voting-weight)
      }))
    )
    
    ;; Update member activity
    (map-set dao-members caller (merge member-data {
      votes-cast: (+ (get votes-cast member-data) u1),
      last-activity: stacks-block-height
    }))
    
    (ok true)
  )
)

;; Execute approved proposal after delay period
(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals proposal-id) ERR-PROPOSAL-NOT-FOUND))
    (category (unwrap! (map-get? proposal-categories (get proposal-type proposal)) ERR-UNAUTHORIZED))
  )
    (asserts! (>= stacks-block-height (+ (get voting-end proposal) EXECUTION-DELAY)) ERR-EXECUTION-DELAY-ACTIVE)
    (asserts! (not (get executed proposal)) ERR-PROPOSAL-EXECUTED)
    
    ;; Check if proposal passed
    (asserts! (is-proposal-approved proposal-id) ERR-PROPOSAL-REJECTED)
    
    ;; Execute treasury transfer if applicable
    (if (> (get treasury-amount proposal) u0)
      (match (get recipient proposal)
        recipient (begin
          (try! (as-contract (stx-transfer? (get treasury-amount proposal) tx-sender recipient)))
          (var-set treasury-balance (- (var-get treasury-balance) (get treasury-amount proposal)))
        )
        false
      )
      true
    )
    
    ;; Mark as executed
    (map-set proposals proposal-id (merge proposal {
      executed: true,
      execution-height: stacks-block-height
    }))
    
    (ok true)
  )
)

;; Add stake to increase voting power
(define-public (increase-stake (additional-stake uint))
  (let (
    (caller tx-sender)
    (member-data (unwrap! (map-get? dao-members caller) ERR-MEMBER-NOT-FOUND))
  )
    (asserts! (> additional-stake u0) ERR-INSUFFICIENT-BALANCE)
    
    ;; Transfer additional stake
    (try! (stx-transfer? additional-stake caller (as-contract tx-sender)))
    
    ;; Update member stake and voting power
    (let ((new-stake (+ (get stake member-data) additional-stake)))
      (map-set dao-members caller (merge member-data {
        stake: new-stake,
        voting-power: new-stake,
        last-activity: stacks-block-height
      }))
      
      ;; Update total stake
      (var-set total-stake (+ (var-get total-stake) additional-stake))
    )
    
    (ok true)
  )
)

;; Withdraw stake (partial) - reduces voting power
(define-public (withdraw-stake (amount uint))
  (let (
    (caller tx-sender)
    (member-data (unwrap! (map-get? dao-members caller) ERR-MEMBER-NOT-FOUND))
    (current-stake (get stake member-data))
  )
    (asserts! (> amount u0) ERR-INSUFFICIENT-BALANCE)
    (asserts! (>= current-stake (+ amount MIN-STAKE)) ERR-INSUFFICIENT-STAKE)
    
    ;; Update member data
    (let ((new-stake (- current-stake amount)))
      (map-set dao-members caller (merge member-data {
        stake: new-stake,
        voting-power: new-stake,
        last-activity: stacks-block-height
      }))
      
      ;; Update total stake
      (var-set total-stake (- (var-get total-stake) amount))
      
      ;; Transfer stake back to member
      (try! (as-contract (stx-transfer? amount tx-sender caller)))
    )
    
    (ok true)
  )
)

;; Fund treasury
(define-public (fund-treasury (amount uint))
  (begin
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set treasury-balance (+ (var-get treasury-balance) amount))
    (ok true)
  )
)

;; Read-only functions

;; Check if proposal is approved
(define-read-only (is-proposal-approved (proposal-id uint))
  (match (map-get? proposals proposal-id)
    proposal (let (
      (category (unwrap! (map-get? proposal-categories (get proposal-type proposal)) false))
      (quorum-required (/ (* (var-get total-stake) (get quorum-threshold category)) u100))
      (approval-required (/ (* (get total-votes proposal) (get approval-threshold category)) u100))
    )
      (and
        (>= (get total-votes proposal) quorum-required)
        (>= (get yes-votes proposal) approval-required)
        (>= stacks-block-height (get voting-end proposal))
      )
    )
    false
  )
)

;; Calculate current voting power with decay
(define-read-only (calculate-voting-power (member principal))
  (match (map-get? dao-members member)
    member-data (get-voting-weight (get stake member-data) (get last-activity member-data))
    u0
  )
)

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals proposal-id)
)

;; Get member details
(define-read-only (get-member (member principal))
  (map-get? dao-members member)
)

;; Get vote details
(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? member-votes {proposal-id: proposal-id, voter: voter})
)

;; Get DAO statistics
(define-read-only (get-dao-stats)
  {
    total-members: (var-get total-members),
    total-stake: (var-get total-stake),
    treasury-balance: (var-get treasury-balance),
    active-proposals: (- (var-get next-proposal-id) u1),
    dao-active: (var-get dao-active)
  }
)

;; Get proposal category details
(define-read-only (get-category (category-name (string-ascii 20)))
  (map-get? proposal-categories category-name)
)

;; Check if member exists
(define-read-only (is-member (address principal))
  (is-some (map-get? dao-members address))
)

;; Get treasury balance
(define-read-only (get-treasury-balance)
  (var-get treasury-balance)
)

;; Get total active members
(define-read-only (get-total-members)
  (var-get total-members)
)

;; Admin functions (only contract owner)

;; Update DAO parameters (emergency use only)
(define-public (update-dao-status (active bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (var-set dao-active active)
    (ok true)
  )
)

;; Emergency withdrawal function for contract owner
(define-public (emergency-withdraw (amount uint) (recipient principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (not (var-get dao-active)) ERR-UNAUTHORIZED) ;; Only when DAO is inactive
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    (ok true)
  )
)
