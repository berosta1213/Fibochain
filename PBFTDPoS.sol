// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title HybridConsensus
 * @notice Fibonacci + Golden Ratio tabanlı hibrit dPoS + pBFT konsensüs sistemi
 * @dev Tek contract içinde: FibonacciEngine + DelegateManager + pBFT + RewardDistributor
 */
contract HybridConsensus {

    uint256 public constant TOTAL_REWARD       = 100 ether;
    uint256 public constant USER_SHARE_BPS     = 6180;   // 61.80%
    uint256 public constant DELEGATE_SHARE_BPS = 3820;   // 38.20%
    uint256 public constant BPS_DENOMINATOR    = 10_000;

    // Block capacity — Golden Ratio split
    uint256 public constant MAX_CAPACITY       = 1000;
    uint256 public constant ACTIVE_CAPACITY    = 618;    // 61.8%
    uint256 public constant RESERVE_CAPACITY   = 382;    // 38.2%

    // pBFT fault tolerance: need 2/3 + 1 confirmations
    uint256 public constant PBFT_THRESHOLD_BPS = 6667;   // 66.67%

    address public owner;
    uint256 public epochNumber;

    // FIBONACCI System 
    // First 13 Fibonacci numbers  (index 0..12)
    uint256[13] private FIB = [1, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 144, 233];

    /// Range 0 to 12 (0-indexed, max index 12)
    function getFib(uint256 n) public view returns (uint256) {
        require(n < 13, "Fib index out of range");
        return FIB[n];
    }

    /// Message delay for node n (congestion control)
    function fibMessagingDelay(uint256 nodeIndex) public view returns (uint256) {
        return getFib(nodeIndex % 8); // cycle through 1,1,2,3,5,8,13,21
    }

    /// Fibonacci-based hash table
    function fibHashSlot(bytes32 txHash) public view returns (uint256) {
        uint256 raw = uint256(txHash) % getFib(12); // mod 233
        return raw;
    }

    // DELEGATE System (DPoS)

    struct Delegate {
        address addr;
        uint256 votes;
        uint256 blocksProduced;   // total blocks produced this epoch
        uint256 fibIndex;         // current position in Fibonacci schedule
        bool    active;
    }

    struct UserGroup {
        address[] members;
        address   chosenDelegate;
    }

    mapping(uint256 => Delegate)   public delegates;      // delegateId => Delegate
    mapping(uint256 => UserGroup)  public userGroups;     // groupId => UserGroup
    mapping(address => uint256)    public addressToDelegate;
    mapping(address => bool)       public isDelegate;

    uint256 public delegateCount;
    uint256 public userGroupCount;

    event DelegateRegistered(uint256 indexed delegateId, address addr);
    event VoteCast(uint256 indexed groupId, uint256 indexed delegateId);
    event DelegateActivated(uint256 indexed delegateId);

    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _;
    }

    constructor() {
        owner = msg.sender;
    }

    /// Register a new delegate
    function registerDelegate(address _addr) external onlyOwner returns (uint256) {
        require(!isDelegate[_addr], "Already a delegate");
        uint256 id = delegateCount++;
        delegates[id] = Delegate({
            addr:          _addr,
            votes:         0,
            blocksProduced: 0,
            fibIndex:      0,
            active:        false
        });
        addressToDelegate[_addr] = id;
        isDelegate[_addr] = true;
        emit DelegateRegistered(id, _addr);
        return id;
    }

    /// Register a new delegate
    function createUserGroup(address[] calldata members) external onlyOwner returns (uint256) {
        uint256 gid = userGroupCount++;
        userGroups[gid].members = members;
        return gid;
    }

    /// Register a new delegate
    function voteForDelegate(uint256 groupId, uint256 delegateId) external {
        require(groupId < userGroupCount, "Invalid group");
        require(delegateId < delegateCount, "Invalid delegate");

        UserGroup storage g = userGroups[groupId];

        // Membership check
        bool found = false;
        for (uint256 i = 0; i < g.members.length; i++) {
            if (g.members[i] == msg.sender) { found = true; break; }
        }
        require(found, "Not in group");

        g.chosenDelegate = delegates[delegateId].addr;
        delegates[delegateId].votes++;

        // Activate if at least one vote
        if (!delegates[delegateId].active) {
            delegates[delegateId].active = true;
            emit DelegateActivated(delegateId);
        }

        emit VoteCast(groupId, delegateId);
    }

    // FIBONACCI BLOCK PRODUCTION SCHEDULE

    // Each delegate produces per Fibonacci: 1,1,2,3,5,8,13

    struct BlockRecord {
        uint256   delegateId;
        uint256   blockCount;
        uint256   epoch;
        uint256   timestamp;
        bytes32   blockHash;
        bool      pBFTConfirmed;
    }

    BlockRecord[] public blockRecords;

    event BlocksProduced(uint256 indexed delegateId, uint256 count, bytes32 blockHash);

    /// Delege fibonacci takvimin oluşturur
    function produceBlocks(bytes32 _blockHash) external returns (uint256 produced) {
        require(isDelegate[msg.sender], "Not a delegate");
        uint256 did = addressToDelegate[msg.sender];
        Delegate storage d = delegates[did];
        require(d.active, "Delegate not active");

        // Number of blocks produced
        produced = getFib(d.fibIndex);

        blockRecords.push(BlockRecord({
            delegateId:    did,
            blockCount:    produced,
            epoch:         epochNumber,
            timestamp:     block.timestamp,
            blockHash:     _blockHash,
            pBFTConfirmed: false
        }));

        d.blocksProduced += produced;

        // Advance fibonacci index (cycle 0..6 = values 1,1,2,3,5,8,13)
        d.fibIndex = (d.fibIndex + 1) % 7;

        emit BlocksProduced(did, produced, _blockHash);
    }

    // pBFT CONSENSUS MODULE

    // Per-block delegate votes (2/3+1 threshold)
    mapping(uint256 => mapping(address => bool)) public pBFTVotes;  // recordIdx => voter => voted
    mapping(uint256 => uint256)                  public pBFTVoteCount;

    event pBFTVoteCast(uint256 indexed recordIdx, address voter, uint256 totalVotes);
    event pBFTConfirmed(uint256 indexed recordIdx);

    function castPBFTVote(uint256 recordIdx) external {
        require(isDelegate[msg.sender], "Not a delegate");
        require(recordIdx < blockRecords.length, "Invalid record");
        require(!pBFTVotes[recordIdx][msg.sender], "Already voted");
        require(!blockRecords[recordIdx].pBFTConfirmed, "Already confirmed");

        pBFTVotes[recordIdx][msg.sender] = true;
        pBFTVoteCount[recordIdx]++;

        emit pBFTVoteCast(recordIdx, msg.sender, pBFTVoteCount[recordIdx]);

        // Threshold check: need > 2/3 of active delegates
        uint256 activeCount = _countActiveDelegates();
        uint256 required = (activeCount * PBFT_THRESHOLD_BPS) / BPS_DENOMINATOR + 1;

        if (pBFTVoteCount[recordIdx] >= required) {
            blockRecords[recordIdx].pBFTConfirmed = true;
            emit pBFTConfirmed(recordIdx);
        }
    }

    function _countActiveDelegates() internal view returns (uint256 count) {
        for (uint256 i = 0; i < delegateCount; i++) {
            if (delegates[i].active) count++;
        }
    }

    // Fibonacci Hash Table + pBFT

    struct Transaction {
        bytes32 txHash;
        address sender;
        uint256 amount;
        bool    verified;
        uint256 retryCount;
        uint256 hashSlot;     // Fibonacci hash slot
    }

    mapping(bytes32 => Transaction) public transactions;
    mapping(uint256 => bytes32[])   public hashTable;    // fibSlot => txHashes
    uint256 public activeTxCount;
    uint256 public reserveTxCount;

    event TransactionSubmitted(bytes32 txHash, uint256 hashSlot);
    event TransactionVerified(bytes32 txHash);
    event TransactionRetried(bytes32 txHash, uint256 retryCount);
    event CapacityReserveUsed(uint256 reserveUsed);

    /// @notice add fibonacci hash table
    function submitTransaction(bytes32 txHash, uint256 amount) external {
        require(transactions[txHash].txHash == bytes32(0), "Tx exists");

        uint256 slot = fibHashSlot(txHash);
        transactions[txHash] = Transaction({
            txHash:     txHash,
            sender:     msg.sender,
            amount:     amount,
            verified:   false,
            retryCount: 0,
            hashSlot:   slot
        });
        hashTable[slot].push(txHash);

        emit TransactionSubmitted(txHash, slot);
    }

    /// Verify transaction (delegates only)
    function verifyTransaction(bytes32 txHash) external {
        require(isDelegate[msg.sender], "Not a delegate");
        Transaction storage t = transactions[txHash];
        require(t.txHash != bytes32(0), "Tx not found");
        require(!t.verified, "Already verified");

        // Capacity check (Golden Ratio split)
        if (activeTxCount < ACTIVE_CAPACITY) {
            t.verified = true;
            activeTxCount++;
            emit TransactionVerified(txHash);
        } else if (reserveTxCount < RESERVE_CAPACITY) {
            t.verified = true;
            reserveTxCount++;
            emit CapacityReserveUsed(reserveTxCount);
            emit TransactionVerified(txHash);
        } else {
            // Retry — Fibonacci backoff
            t.retryCount++;
            emit TransactionRetried(txHash, t.retryCount);
            revert("Capacity full, retry later");
        }
    }

    /// Reset capacity at the end of epoch  
    function resetCapacity() external onlyOwner {
        activeTxCount  = 0;
        reserveTxCount = 0;
        epochNumber++;
    }

    // Reward Distributor (Golden Ratio: 61.8% users / 38.2% delegates)

    mapping(address => uint256) public pendingRewards;

    event RewardsDistributed(uint256 epoch, uint256 toUsers, uint256 toDelegates);
    event RewardClaimed(address indexed recipient, uint256 amount);

    ///  Total reward must be sent (100 ether) 
    function distributeRewards(address[] calldata userAddresses) external payable onlyOwner {
        require(msg.value == TOTAL_REWARD, "Must send 100 ether");
        require(userAddresses.length > 0, "No users");

        uint256 activeDelCount = _countActiveDelegates();
        require(activeDelCount > 0, "No active delegates");

        // Golden ratio split
        uint256 toUsers     = (TOTAL_REWARD * USER_SHARE_BPS)     / BPS_DENOMINATOR; // 61.8 ether
        uint256 toDelegates = (TOTAL_REWARD * DELEGATE_SHARE_BPS) / BPS_DENOMINATOR; // 38.2 ether

        // Equal distribution among users
        uint256 perUser = toUsers / userAddresses.length;
        for (uint256 i = 0; i < userAddresses.length; i++) {
            pendingRewards[userAddresses[i]] += perUser;
        }

        // Distribution by blocks produced (Fibonacci schedule)
        uint256 totalBlocks = _totalBlocksThisEpoch();
        if (totalBlocks == 0) {
            // Equal split if no blocks yet
            uint256 perDelegate = toDelegates / activeDelCount;
            for (uint256 i = 0; i < delegateCount; i++) {
                if (delegates[i].active) {
                    pendingRewards[delegates[i].addr] += perDelegate;
                }
            }
        } else {
            for (uint256 i = 0; i < delegateCount; i++) {
                if (delegates[i].active && delegates[i].blocksProduced > 0) {
                    uint256 share = (toDelegates * delegates[i].blocksProduced) / totalBlocks;
                    pendingRewards[delegates[i].addr] += share;
                }
            }
        }

        emit RewardsDistributed(epochNumber, toUsers, toDelegates);
    }

    /// Claim reward
    function claimReward() external {
        uint256 amount = pendingRewards[msg.sender];
        require(amount > 0, "No rewards");
        pendingRewards[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        require(ok, "Transfer failed");
        emit RewardClaimed(msg.sender, amount);
    }

    function _totalBlocksThisEpoch() internal view returns (uint256 total) {
        for (uint256 i = 0; i < delegateCount; i++) {
            total += delegates[i].blocksProduced;
        }
    }

    // End

    function getBlockRecordCount() external view returns (uint256) {
        return blockRecords.length;
    }

    function getHashTableSlot(uint256 slot) external view returns (bytes32[] memory) {
        return hashTable[slot];
    }

    function getDelegateInfo(uint256 delegateId) external view returns (
        address addr,
        uint256 votes,
        uint256 blocksProduced,
        uint256 nextFibBlocks,
        bool    active
    ) {
        Delegate storage d = delegates[delegateId];
        return (d.addr, d.votes, d.blocksProduced, getFib(d.fibIndex), d.active);
    }

    function getSystemStatus() external view returns (
        uint256 epoch,
        uint256 activeDelegates,
        uint256 totalBlockRecords,
        uint256 activeTx,
        uint256 reserveTx,
        uint256 remainingActive,
        uint256 remainingReserve
    ) {
        return (
            epochNumber,
            _countActiveDelegates(),
            blockRecords.length,
            activeTxCount,
            reserveTxCount,
            ACTIVE_CAPACITY  - activeTxCount,
            RESERVE_CAPACITY - reserveTxCount
        );
    }

    // =====================================================================
    // RECEIVE ETH
    // =====================================================================
    receive() external payable {}
}
