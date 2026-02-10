;; ReliefDAO - Disaster Relief Decentralized Autonomous Organization
;; A DAO for coordinating and funding disaster relief efforts through blockchain governance

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INVALID_PROPOSAL (err u101))
(define-constant ERR_VOTING_ENDED (err u102))
(define-constant ERR_VOTING_ACTIVE (err u103))
(define-constant ERR_INSUFFICIENT_FUNDS (err u104))
(define-constant ERR_ALREADY_VOTED (err u105))
(define-constant ERR_NOT_MEMBER (err u106))
(define-constant ERR_PROPOSAL_NOT_APPROVED (err u107))
(define-constant ERR_INVALID_AMOUNT (err u108))
(define-constant ERR_EMERGENCY_ONLY (err u109))

;; Voting and governance parameters
(define-constant VOTING_PERIOD u10080)  ;; ~7 days in blocks (assuming 10 min blocks)
(define-constant QUORUM_THRESHOLD u30)  ;; 30% of members must vote
(define-constant APPROVAL_THRESHOLD u50) ;; 50% approval needed
(define-constant MIN_PROPOSAL_AMOUNT u1000000) ;; 1 STX minimum
(define-constant MAX_PROPOSAL_AMOUNT u100000000) ;; 100 STX maximum

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var next-proposal-id uint u1)
(define-data-var total-members uint u0)
(define-data-var treasury-balance uint u0)
(define-data-var emergency-mode bool false)

;; Data Maps

;; Member registry with voting power and contribution tracking
(define-map members 
  { member: principal }
  { 
    joined-at: uint,
    voting-power: uint,
    total-contributed: uint,
    is-active: bool,
    proposals-created: uint
  }
)

;; Relief proposals with comprehensive metadata
(define-map proposals
  { proposal-id: uint }
  {
    creator: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    funding-goal: uint,
    current-funding: uint,
    created-at: uint,
    voting-ends: uint,
    status: (string-ascii 20),  ;; "active", "approved", "rejected", "executed", "emergency"
    yes-votes: uint,
    no-votes: uint,
    total-voters: uint,
    beneficiary: principal,
    is-emergency: bool
  }
)

;; Voting records to prevent double voting
(define-map votes
  { proposal-id: uint, voter: principal }
  { 
    vote: bool,  ;; true = yes, false = no
    voting-power: uint,
    voted-at: uint
  }
)

;; Treasury contributions tracking
(define-map contributions
  { contributor: principal }
  {
    total-amount: uint,
    contribution-count: uint,
    first-contribution: uint,
    last-contribution: uint
  }
)

;; Fund allocations per proposal
(define-map proposal-funding
  { proposal-id: uint }
  {
    allocated-amount: uint,
    distributed-amount: uint,
    distribution-date: uint,
    is-distributed: bool
  }
)

;; Emergency response tracking
(define-map emergency-responses
  { response-id: uint }
  {
    proposal-id: uint,
    authorized-by: principal,
    amount-released: uint,
    release-date: uint,
    justification: (string-ascii 200)
  }
)

;; Private Functions

;; Check if caller is authorized admin
(define-private (is-authorized)
  (is-eq tx-sender CONTRACT_OWNER)
)

;; Check if contract is not paused
(define-private (is-not-paused)
  (not (var-get contract-paused))
)

;; Check if user is active member
(define-private (is-active-member (member principal))
  (match (map-get? members { member: member })
    member-data (get is-active member-data)
    false
  )
)

;; Calculate voting power based on contribution and membership duration
(define-private (calculate-voting-power (member principal))
  (match (map-get? members { member: member })
    member-data 
      (let 
        (
          (contribution-weight (/ (get total-contributed member-data) u1000000))
          (time-weight (/ (- stacks-block-height (get joined-at member-data)) u1000))
        )
        (+ u1 contribution-weight time-weight)
      )
    u0
  )
)

;; Check if proposal voting period is active
(define-private (is-voting-active (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-data
      (< stacks-block-height (get voting-ends proposal-data))
    false
  )
)

;; Check if proposal meets quorum requirements
(define-private (meets-quorum (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-data
      (let 
        (
          (total-voters (get total-voters proposal-data))
          (member-count (var-get total-members))
          (quorum-needed (/ (* member-count QUORUM_THRESHOLD) u100))
        )
        (>= total-voters quorum-needed)
      )
    false
  )
)

;; Check if proposal is approved
(define-private (is-proposal-approved (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-data
      (let
        (
          (yes-votes (get yes-votes proposal-data))
          (total-votes (+ (get yes-votes proposal-data) (get no-votes proposal-data)))
          (approval-percentage (if (> total-votes u0)
                                 (/ (* yes-votes u100) total-votes)
                                 u0))
        )
        (and 
          (meets-quorum proposal-id)
          (>= approval-percentage APPROVAL_THRESHOLD)
        )
      )
    false
  )
)

;; Update proposal status based on voting results
(define-private (update-proposal-status (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-data
      (let 
        (
          (is-approved (is-proposal-approved proposal-id))
          (new-status (if is-approved "approved" "rejected"))
        )
        (map-set proposals 
          { proposal-id: proposal-id }
          (merge proposal-data { status: new-status })
        )
        (ok new-status)
      )
    ERR_INVALID_PROPOSAL
  )
)

;; Public Functions

;; Member registration and management
(define-public (register-member)
  (let 
    (
      (member tx-sender)
      (existing-member (map-get? members { member: member }))
    )
    (asserts! (is-not-paused) ERR_UNAUTHORIZED)
    (asserts! (is-none existing-member) ERR_UNAUTHORIZED)
    
    (map-set members 
      { member: member }
      {
        joined-at: stacks-block-height,
        voting-power: u1,
        total-contributed: u0,
        is-active: true,
        proposals-created: u0
      }
    )
    
    (var-set total-members (+ (var-get total-members) u1))
    (ok true)
  )
)

;; Contribute to treasury
(define-public (contribute-to-treasury (amount uint))
  (let 
    (
      (contributor tx-sender)
      (existing-contribution (default-to 
                               { total-amount: u0, contribution-count: u0, 
                                 first-contribution: u0, last-contribution: u0 }
                               (map-get? contributions { contributor: contributor })))
    )
    (asserts! (is-not-paused) ERR_UNAUTHORIZED)
    (asserts! (is-active-member contributor) ERR_NOT_MEMBER)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? amount contributor (as-contract tx-sender)))
    
    ;; Update treasury balance
    (var-set treasury-balance (+ (var-get treasury-balance) amount))
    
    ;; Update member contribution data
    (match (map-get? members { member: contributor })
      member-data
        (map-set members
          { member: contributor }
          (merge member-data 
            { 
              total-contributed: (+ (get total-contributed member-data) amount),
              voting-power: (calculate-voting-power contributor)
            }
          )
        )
      false
    )
    
    ;; Update contribution tracking
    (map-set contributions
      { contributor: contributor }
      {
        total-amount: (+ (get total-amount existing-contribution) amount),
        contribution-count: (+ (get contribution-count existing-contribution) u1),
        first-contribution: (if (is-eq (get contribution-count existing-contribution) u0)
                              stacks-block-height
                              (get first-contribution existing-contribution)),
        last-contribution: stacks-block-height
      }
    )
    
    (ok amount)
  )
)

;; Create a new relief proposal
(define-public (create-proposal (title (string-ascii 100)) 
                               (description (string-ascii 500))
                               (funding-goal uint)
                               (beneficiary principal))
  (let 
    (
      (creator tx-sender)
      (proposal-id (var-get next-proposal-id))
      (voting-end (+ stacks-block-height VOTING_PERIOD))
    )
    (asserts! (is-not-paused) ERR_UNAUTHORIZED)
    (asserts! (is-active-member creator) ERR_NOT_MEMBER)
    (asserts! (>= funding-goal MIN_PROPOSAL_AMOUNT) ERR_INVALID_AMOUNT)
    (asserts! (<= funding-goal MAX_PROPOSAL_AMOUNT) ERR_INVALID_AMOUNT)
    (asserts! (>= (var-get treasury-balance) funding-goal) ERR_INSUFFICIENT_FUNDS)
    
    ;; Create proposal
    (map-set proposals
      { proposal-id: proposal-id }
      {
        creator: creator,
        title: title,
        description: description,
        funding-goal: funding-goal,
        current-funding: u0,
        created-at: stacks-block-height,
        voting-ends: voting-end,
        status: "active",
        yes-votes: u0,
        no-votes: u0,
        total-voters: u0,
        beneficiary: beneficiary,
        is-emergency: false
      }
    )
    
    ;; Initialize funding tracking
    (map-set proposal-funding
      { proposal-id: proposal-id }
      {
        allocated-amount: u0,
        distributed-amount: u0,
        distribution-date: u0,
        is-distributed: false
      }
    )
    
    ;; Update member proposal count
    (match (map-get? members { member: creator })
      member-data
        (map-set members
          { member: creator }
          (merge member-data 
            { proposals-created: (+ (get proposals-created member-data) u1) }
          )
        )
      false
    )
    
    (var-set next-proposal-id (+ proposal-id u1))
    (ok proposal-id)
  )
)

;; Vote on a proposal
(define-public (vote-on-proposal (proposal-id uint) (vote bool))
  (let 
    (
      (voter tx-sender)
      (voting-power (calculate-voting-power voter))
      (existing-vote (map-get? votes { proposal-id: proposal-id, voter: voter }))
    )
    (asserts! (is-not-paused) ERR_UNAUTHORIZED)
    (asserts! (is-active-member voter) ERR_NOT_MEMBER)
    (asserts! (is-voting-active proposal-id) ERR_VOTING_ENDED)
    (asserts! (is-none existing-vote) ERR_ALREADY_VOTED)
    
    ;; Record vote
    (map-set votes
      { proposal-id: proposal-id, voter: voter }
      {
        vote: vote,
        voting-power: voting-power,
        voted-at: stacks-block-height
      }
    )
    
    ;; Update proposal vote counts
    (match (map-get? proposals { proposal-id: proposal-id })
      proposal-data
        (map-set proposals
          { proposal-id: proposal-id }
          (merge proposal-data
            {
              yes-votes: (if vote 
                           (+ (get yes-votes proposal-data) voting-power)
                           (get yes-votes proposal-data)),
              no-votes: (if vote 
                          (get no-votes proposal-data)
                          (+ (get no-votes proposal-data) voting-power)),
              total-voters: (+ (get total-voters proposal-data) u1)
            }
          )
        )
      false
    )
    
    (ok voting-power)
  )
)

;; Finalize proposal voting and update status
(define-public (finalize-proposal (proposal-id uint))
  (let 
    (
      (caller tx-sender)
    )
    (asserts! (is-not-paused) ERR_UNAUTHORIZED)
    (asserts! (not (is-voting-active proposal-id)) ERR_VOTING_ACTIVE)
    
    ;; Update proposal status based on voting results
    (try! (update-proposal-status proposal-id))
    
    ;; If approved, allocate funds
    (if (is-proposal-approved proposal-id)
      (match (map-get? proposals { proposal-id: proposal-id })
        proposal-data
          (begin
            (map-set proposal-funding
              { proposal-id: proposal-id }
              {
                allocated-amount: (get funding-goal proposal-data),
                distributed-amount: u0,
                distribution-date: u0,
                is-distributed: false
              }
            )
            (ok "approved")
          )
        ERR_INVALID_PROPOSAL
      )
      (ok "rejected")
    )
  )
)

;; Distribute approved funds to beneficiary
(define-public (distribute-funds (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-data
      (let 
        (
          (funding-goal (get funding-goal proposal-data))
          (beneficiary (get beneficiary proposal-data))
          (status (get status proposal-data))
        )
        (asserts! (is-not-paused) ERR_UNAUTHORIZED)
        (asserts! (or (is-eq status "approved") (is-eq status "emergency")) ERR_PROPOSAL_NOT_APPROVED)
        (asserts! (>= (var-get treasury-balance) funding-goal) ERR_INSUFFICIENT_FUNDS)
        
        ;; Check funding hasn't been distributed
        (match (map-get? proposal-funding { proposal-id: proposal-id })
          funding-data
            (asserts! (not (get is-distributed funding-data)) ERR_UNAUTHORIZED)
          true
        )
        
        ;; Transfer funds to beneficiary
        (try! (as-contract (stx-transfer? funding-goal tx-sender beneficiary)))
        
        ;; Update treasury balance
        (var-set treasury-balance (- (var-get treasury-balance) funding-goal))
        
        ;; Update funding tracking
        (map-set proposal-funding
          { proposal-id: proposal-id }
          {
            allocated-amount: funding-goal,
            distributed-amount: funding-goal,
            distribution-date: stacks-block-height,
            is-distributed: true
          }
        )
        
        ;; Update proposal status
        (map-set proposals
          { proposal-id: proposal-id }
          (merge proposal-data { status: "executed" })
        )
        
        (ok funding-goal)
      )
    ERR_INVALID_PROPOSAL
  )
)

;; Emergency fund release (admin only)
(define-public (emergency-release (proposal-id uint) (justification (string-ascii 200)))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-data
      (let 
        (
          (funding-goal (get funding-goal proposal-data))
          (beneficiary (get beneficiary proposal-data))
        )
        (asserts! (is-authorized) ERR_UNAUTHORIZED)
        (asserts! (>= (var-get treasury-balance) funding-goal) ERR_INSUFFICIENT_FUNDS)
        
        ;; Mark as emergency approved
        (map-set proposals
          { proposal-id: proposal-id }
          (merge proposal-data { status: "emergency", is-emergency: true })
        )
        
        ;; Record emergency response
        (map-set emergency-responses
          { response-id: proposal-id }
          {
            proposal-id: proposal-id,
            authorized-by: tx-sender,
            amount-released: funding-goal,
            release-date: stacks-block-height,
            justification: justification
          }
        )
        
        ;; Distribute funds immediately
        (try! (distribute-funds proposal-id))
        
        (ok funding-goal)
      )
    ERR_INVALID_PROPOSAL
  )
)

;; Admin functions

;; Pause/unpause contract
(define-public (toggle-pause)
  (begin
    (asserts! (is-authorized) ERR_UNAUTHORIZED)
    (var-set contract-paused (not (var-get contract-paused)))
    (ok (var-get contract-paused))
  )
)

;; Toggle emergency mode
(define-public (toggle-emergency-mode)
  (begin
    (asserts! (is-authorized) ERR_UNAUTHORIZED)
    (var-set emergency-mode (not (var-get emergency-mode)))
    (ok (var-get emergency-mode))
  )
)

;; Read-only functions

;; Get member information
(define-read-only (get-member-info (member principal))
  (map-get? members { member: member })
)

;; Get proposal information
(define-read-only (get-proposal-info (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

;; Get voting information
(define-read-only (get-vote-info (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

;; Get treasury balance
(define-read-only (get-treasury-balance)
  (var-get treasury-balance)
)

;; Get total members
(define-read-only (get-total-members)
  (var-get total-members)
)

;; Get contract status
(define-read-only (get-contract-status)
  {
    is-paused: (var-get contract-paused),
    emergency-mode: (var-get emergency-mode),
    treasury-balance: (var-get treasury-balance),
    total-members: (var-get total-members),
    next-proposal-id: (var-get next-proposal-id)
  }
)

