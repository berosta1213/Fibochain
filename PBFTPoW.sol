// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title PBFTPoW
 * @notice Baseline model for comparative analysis: pBFT + Proof-of-Work.
 * @dev CONTROLLED COMPARISON DESIGN
 *      Held CONSTANT across all three compared models (identical to the other
 *      two contracts), so any difference in distribution metrics is due ONLY
 *      to the validator selection mechanism:
 *
 *        - pBFT confirmation layer (2/3 + 1 threshold)
 *        - Fibonacci block production schedule (1,1,2,3,5,8,13)
 *        - Golden Ratio reward split (61.8% users / 38.2% miners)
 *        - Golden Ratio capacity split (618 active / 382 reserve)
 *        - TOTAL_REWARD = 100 ether, epoch structure
 *
 *      INDEPENDENT VARIABLE: miners are selected and ranked by HASH POWER
 *      (Proof-of-Work). Block production turns are won proportionally to a
 *      miner's declared hash power. PoW is simulated deterministically on-chain
 *      (no real hashing in the EVM): each miner registers a hashPower weight,
 *      and turn frequency is proportional to hashPower / totalHashPower.
 */
contract PBFTPoW {

    // =====================================================================
    // CONSTANTS & STATE  (held constant across all models)
    // =====================================================================

    uint256 public constant TOTAL_REWARD       = 100 ether;
    uint256 public constant USER_SHARE_BPS     = 6180;   // 61.80% (Golden Ratio)
    uint256 public constant DELEGATE_SHARE_BPS = 3820;   // 38.20% (Golden Ratio)
    uint256 public constant BPS_DENOMINATOR    = 10_000;

    uint256 public constant MAX_CAPACITY       = 1000;
    uint256 public constant ACTIVE_CAPACITY    = 618;    // 61.8%
    uint256 public constant RESERVE_CAPACITY   = 382;    // 38.2%

    uint256 public constant PBFT_THRESHOLD_BPS = 6667;   // 66.67% (2/3 + 1)

    // PoW-specific: minimum hash power to participate as a miner
    uint256 public constant MIN_HASHPOWER      = 1;

    address public owner;
    uint256 public epochNumber;

    // =====================================================================
    // FIBONACCI ENGINE  (identical — held constant)
    // =====================================================================

    uint256[13] private FIB = [1, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 144, 233];

    function getFib(uint256 n) public view returns (uint256) {
        require(n < 13, "Fib index out of range");
        return FIB[n];
    }

    function fibMessagingDelay(uint256 nodeIndex) public view returns (uint256) {
        return getFib(nodeIndex % 8);
    }

    function fibHashSlot(bytes32 txHash) public view returns (uint256) {
        return uint256(txHash) % getFib(12); // mod 233
    }

    // =====================================================================
    // MINER MANAGER (PoW)  — INDEPENDENT VARIABLE
    // =====================================================================
    // Selection is by HASH POWER. A miner with more declared hash power wins
    // more block production turns — the classic PoW concentration effect we
    // measure against the equal-turn DPoS schedule of FiboChain.

    struct Miner {
        address addr;
        uint256 hashPower;        // PoW weight
        uint256 blocksProduced;
        uint256 fibIndex;         // position in Fibonacci schedule (held constant)
        bool    active;
    }

    mapping(uint256 => Miner)   public miners;          // minerId => Miner
    mapping(address => uint256) public addressToMiner;
    mapping(address => bool)    public isMiner;

    uint256 public minerCount;
    uint256 public totalHashPower;

    event MinerRegistered(uint256 indexed minerId, address addr, uint256 hashPower);
    event MinerActivated(uint256 indexed minerId);
    event HashPowerAdded(uint256 indexed minerId, uint256 newHashPower);

    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _;
    }

    constructor() {
        owner = msg.sender;
    }

    /// @notice Register as a miner with a hash-power weight (PoW selection).
    /// @dev Activation is hash-power-driven; no stake locking and no voting.
    function registerMiner(uint256 _hashPower) external returns (uint256) {
        require(!isMiner[msg.sender], "Already a miner");
        require(_hashPower >= MIN_HASHPOWER, "Hash power below minimum");

        uint256 id = minerCount++;
        miners[id] = Miner({
            addr:           msg.sender,
            hashPower:      _hashPower,
            blocksProduced: 0,
            fibIndex:       0,
            active:         true            // hash-power-driven activation
        });
        addressToMiner[msg.sender] = id;
        isMiner[msg.sender] = true;
        totalHashPower += _hashPower;

        emit MinerRegistered(id, msg.sender, _hashPower);
        emit MinerActivated(id);
        return id;
    }

    /// @notice Increase declared hash power (raises PoW weight)
    function addHashPower(uint256 minerId, uint256 extra) external {
        require(minerId < minerCount, "Invalid miner");
        require(miners[minerId].addr == msg.sender, "Not your miner");
        require(extra > 0, "No hash power added");

        miners[minerId].hashPower += extra;
        totalHashPower += extra;

        emit HashPowerAdded(minerId, miners[minerId].hashPower);
    }

    function _countActiveMiners() internal view returns (uint256 count) {
        for (uint256 i = 0; i < minerCount; i++) {
            if (miners[i].active) count++;
        }
    }

    // =====================================================================
    // FIBONACCI BLOCK PRODUCTION  (schedule held constant)
    // =====================================================================
    // KEY DIFFERENCE vs FiboChain: turn frequency is HASH-POWER-weighted.
    // High-hashpower miners win disproportionately many turns, concentrating
    // block production even more sharply than PoS (work tends to centralize
    // faster than stake). Fibonacci VALUES per turn are identical.

    struct BlockRecord {
        uint256 minerId;
        uint256 blockCount;
        uint256 epoch;
        uint256 timestamp;
        bytes32 blockHash;
        bool    pBFTConfirmed;
    }

    BlockRecord[] public blockRecords;

    event BlocksProduced(uint256 indexed minerId, uint256 count, bytes32 blockHash);

    /// @notice Miner produces Fibonacci-scheduled blocks.
    /// @dev Turn frequency is hash-power-weighted (PoW). Per-call block count
    ///      uses the SAME Fibonacci schedule as FiboChain and PBFTPoS.
    function produceBlocks(bytes32 _blockHash) external returns (uint256 produced) {
        require(isMiner[msg.sender], "Not a miner");
        uint256 mid = addressToMiner[msg.sender];
        Miner storage m = miners[mid];
        require(m.active, "Miner not active");

        produced = getFib(m.fibIndex);

        blockRecords.push(BlockRecord({
            minerId:       mid,
            blockCount:    produced,
            epoch:         epochNumber,
            timestamp:     block.timestamp,
            blockHash:     _blockHash,
            pBFTConfirmed: false
        }));

        m.blocksProduced += produced;
        m.fibIndex = (m.fibIndex + 1) % 7;   // cycle 1,1,2,3,5,8,13 (constant)

        emit BlocksProduced(mid, produced, _blockHash);
    }

    /// @notice Hash-power-weighted production entitlement (PoW turn allocation).
    /// @dev Used by the off-chain simulator to assign turns proportional to
    ///      hash power. This concentrates production toward high-hashpower
    ///      miners — the effect measured against FiboChain.
    function hashWeightedTurns(uint256 minerId, uint256 totalTurns)
        external view returns (uint256)
    {
        require(minerId < minerCount, "Invalid miner");
        if (totalHashPower == 0) return 0;
        return (miners[minerId].hashPower * totalTurns) / totalHashPower;
    }

    // =====================================================================
    // pBFT CONSENSUS MODULE  (identical — held constant)
    // =====================================================================

    mapping(uint256 => mapping(address => bool)) public pBFTVotes;
    mapping(uint256 => uint256)                  public pBFTVoteCount;

    event pBFTVoteCast(uint256 indexed recordIdx, address voter, uint256 totalVotes);
    event pBFTConfirmed(uint256 indexed recordIdx);

    function castPBFTVote(uint256 recordIdx) external {
        require(isMiner[msg.sender], "Not a miner");
        require(recordIdx < blockRecords.length, "Invalid record");
        require(!pBFTVotes[recordIdx][msg.sender], "Already voted");
        require(!blockRecords[recordIdx].pBFTConfirmed, "Already confirmed");

        pBFTVotes[recordIdx][msg.sender] = true;
        pBFTVoteCount[recordIdx]++;

        emit pBFTVoteCast(recordIdx, msg.sender, pBFTVoteCount[recordIdx]);

        uint256 activeCount = _countActiveMiners();
        uint256 required = (activeCount * PBFT_THRESHOLD_BPS) / BPS_DENOMINATOR + 1;

        if (pBFTVoteCount[recordIdx] >= required) {
            blockRecords[recordIdx].pBFTConfirmed = true;
            emit pBFTConfirmed(recordIdx);
        }
    }

    // =====================================================================
    // TRANSACTION VERIFICATION  (Fibonacci hash table + GR capacity — constant)
    // =====================================================================

    struct Transaction {
        bytes32 txHash;
        address sender;
        uint256 amount;
        bool    verified;
        uint256 retryCount;
        uint256 hashSlot;
    }

    mapping(bytes32 => Transaction) public transactions;
    mapping(uint256 => bytes32[])   public hashTable;
    uint256 public activeTxCount;
    uint256 public reserveTxCount;

    event TransactionSubmitted(bytes32 txHash, uint256 hashSlot);
    event TransactionVerified(bytes32 txHash);
    event TransactionRetried(bytes32 txHash, uint256 retryCount);
    event CapacityReserveUsed(uint256 reserveUsed);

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

    function verifyTransaction(bytes32 txHash) external {
        require(isMiner[msg.sender], "Not a miner");
        Transaction storage t = transactions[txHash];
        require(t.txHash != bytes32(0), "Tx not found");
        require(!t.verified, "Already verified");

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
            t.retryCount++;
            emit TransactionRetried(txHash, t.retryCount);
            revert("Capacity full, retry later");
        }
    }

    function resetCapacity() external onlyOwner {
        activeTxCount  = 0;
        reserveTxCount = 0;
        epochNumber++;
    }

    // =====================================================================
    // REWARD DISTRIBUTOR  (Golden Ratio split held constant)
    // =====================================================================
    // Same 61.8/38.2 split. Within the miner share, blocks produced are
    // hash-power-weighted, so the miner-share distribution inherits PoW
    // concentration. Same formula, different (more concentrated) input.

    mapping(address => uint256) public pendingRewards;

    event RewardsDistributed(uint256 epoch, uint256 toUsers, uint256 toMiners);
    event RewardClaimed(address indexed recipient, uint256 amount);

    function distributeRewards(address[] calldata userAddresses) external payable onlyOwner {
        require(msg.value == TOTAL_REWARD, "Must send 100 ether");
        require(userAddresses.length > 0, "No users");

        uint256 activeMinerCount = _countActiveMiners();
        require(activeMinerCount > 0, "No active miners");

        uint256 toUsers  = (TOTAL_REWARD * USER_SHARE_BPS)     / BPS_DENOMINATOR;
        uint256 toMiners = (TOTAL_REWARD * DELEGATE_SHARE_BPS) / BPS_DENOMINATOR;

        uint256 perUser = toUsers / userAddresses.length;
        for (uint256 i = 0; i < userAddresses.length; i++) {
            pendingRewards[userAddresses[i]] += perUser;
        }

        uint256 totalBlocks = _totalBlocksThisEpoch();
        if (totalBlocks == 0) {
            uint256 perMiner = toMiners / activeMinerCount;
            for (uint256 i = 0; i < minerCount; i++) {
                if (miners[i].active) {
                    pendingRewards[miners[i].addr] += perMiner;
                }
            }
        } else {
            for (uint256 i = 0; i < minerCount; i++) {
                if (miners[i].active && miners[i].blocksProduced > 0) {
                    uint256 share = (toMiners * miners[i].blocksProduced) / totalBlocks;
                    pendingRewards[miners[i].addr] += share;
                }
            }
        }

        emit RewardsDistributed(epochNumber, toUsers, toMiners);
    }

    function claimReward() external {
        uint256 amount = pendingRewards[msg.sender];
        require(amount > 0, "No rewards");
        pendingRewards[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        require(ok, "Transfer failed");
        emit RewardClaimed(msg.sender, amount);
    }

    function _totalBlocksThisEpoch() internal view returns (uint256 total) {
        for (uint256 i = 0; i < minerCount; i++) {
            total += miners[i].blocksProduced;
        }
    }

    // =====================================================================
    // VIEW HELPERS  (mirror FiboChain interface for the shared metrics script)
    // =====================================================================

    function getBlockRecordCount() external view returns (uint256) {
        return blockRecords.length;
    }

    function getHashTableSlot(uint256 slot) external view returns (bytes32[] memory) {
        return hashTable[slot];
    }

    /// @notice Mirrors FiboChain's getDelegateInfo so metrics.js can read all
    ///         three contracts through one interface (blocksProduced is the input).
    function getDelegateInfo(uint256 minerId) external view returns (
        address addr,
        uint256 hashPowerOrVotes,
        uint256 blocksProduced,
        uint256 nextFibBlocks,
        bool    active
    ) {
        Miner storage m = miners[minerId];
        return (m.addr, m.hashPower, m.blocksProduced, getFib(m.fibIndex), m.active);
    }

    function getSystemStatus() external view returns (
        uint256 epoch,
        uint256 activeMiners,
        uint256 totalBlockRecords,
        uint256 activeTx,
        uint256 reserveTx,
        uint256 remainingActive,
        uint256 remainingReserve
    ) {
        return (
            epochNumber,
            _countActiveMiners(),
            blockRecords.length,
            activeTxCount,
            reserveTxCount,
            ACTIVE_CAPACITY  - activeTxCount,
            RESERVE_CAPACITY - reserveTxCount
        );
    }

    receive() external payable {}
}
