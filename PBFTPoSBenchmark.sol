// SPDX-License-Identifier: MIT
// TESTNET BENCHMARK ADAPTATION ONLY
// This file mirrors PBFTPoS.sol, except MIN_STAKE is scaled from 1 ether to
// 0.0001 ether so a public-testnet operational benchmark can register multiple
// validators without requiring several faucet ETH. Do not use the scaled stake
// value for economic/fairness conclusions.

pragma solidity ^0.8.20;

/**
 * @title PBFTPoS
 * @notice Baseline model for comparative analysis: pBFT + Proof-of-Stake.
 * @dev CONTROLLED COMPARISON DESIGN
 *      The following are held CONSTANT across all three compared models
 *      (FiboChain / PBFTPoS / PBFTPoW) so that any measured difference in
 *      distribution metrics (Gini, HHI, Nakamoto, Shannon) is attributable
 *      ONLY to the validator selection mechanism:
 *
 *        - pBFT confirmation layer (2/3 + 1 threshold)
 *        - Fibonacci block production schedule (1,1,2,3,5,8,13)
 *        - Golden Ratio reward split (61.8% users / 38.2% validators)
 *        - Golden Ratio capacity split (618 active / 382 reserve)
 *        - TOTAL_REWARD = 100 ether, epoch structure
 *
 *      The ONLY independent variable in this contract is that validators are
 *      selected and ranked by STAKE (Proof-of-Stake), and block production
 *      turns are assigned in order of stake rather than by DPoS election.
 */
contract PBFTPoSBenchmark {

    // =====================================================================
    // CONSTANTS & STATE  (identical to HybridConsensus — held constant)
    // =====================================================================

    uint256 public constant TOTAL_REWARD       = 100 ether;
    uint256 public constant USER_SHARE_BPS     = 6180;   // 61.80% (Golden Ratio)
    uint256 public constant DELEGATE_SHARE_BPS = 3820;   // 38.20% (Golden Ratio)
    uint256 public constant BPS_DENOMINATOR    = 10_000;

    uint256 public constant MAX_CAPACITY       = 1000;
    uint256 public constant ACTIVE_CAPACITY    = 618;    // 61.8%
    uint256 public constant RESERVE_CAPACITY   = 382;    // 38.2%

    uint256 public constant PBFT_THRESHOLD_BPS = 6667;   // 66.67% (2/3 + 1)

    // PoS-specific: minimum stake required to become a validator
    uint256 public constant MIN_STAKE          = 0.0001 ether;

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
    // VALIDATOR MANAGER (PoS)  — INDEPENDENT VARIABLE
    // =====================================================================
    // Unlike DPoS (where user groups VOTE), here validators are ranked by
    // the amount of stake they lock. Activation is stake-driven, not vote-driven.

    struct Validator {
        address addr;
        uint256 stake;            // locked stake (PoS weight)
        uint256 blocksProduced;
        uint256 fibIndex;         // position in Fibonacci schedule (held constant)
        bool    active;
    }

    mapping(uint256 => Validator) public validators;       // validatorId => Validator
    mapping(address => uint256)   public addressToValidator;
    mapping(address => bool)      public isValidator;

    uint256 public validatorCount;
    uint256 public totalStaked;

    event ValidatorRegistered(uint256 indexed validatorId, address addr, uint256 stake);
    event ValidatorActivated(uint256 indexed validatorId);
    event StakeAdded(uint256 indexed validatorId, uint256 newStake);

    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _;
    }

    constructor() {
        owner = msg.sender;
    }

    /// @notice Register as a validator by locking stake (PoS selection)
    /// @dev Activation is automatic once stake >= MIN_STAKE — no voting round.
    function registerValidator() external payable returns (uint256) {
        require(!isValidator[msg.sender], "Already a validator");
        require(msg.value >= MIN_STAKE, "Stake below minimum");

        uint256 id = validatorCount++;
        validators[id] = Validator({
            addr:           msg.sender,
            stake:          msg.value,
            blocksProduced: 0,
            fibIndex:       0,
            active:         true            // stake-driven activation
        });
        addressToValidator[msg.sender] = id;
        isValidator[msg.sender] = true;
        totalStaked += msg.value;

        emit ValidatorRegistered(id, msg.sender, msg.value);
        emit ValidatorActivated(id);
        return id;
    }

    /// @notice Add more stake (increases PoS weight)
    function addStake(uint256 validatorId) external payable {
        require(validatorId < validatorCount, "Invalid validator");
        require(validators[validatorId].addr == msg.sender, "Not your validator");
        require(msg.value > 0, "No stake sent");

        validators[validatorId].stake += msg.value;
        totalStaked += msg.value;

        emit StakeAdded(validatorId, validators[validatorId].stake);
    }

    function _countActiveValidators() internal view returns (uint256 count) {
        for (uint256 i = 0; i < validatorCount; i++) {
            if (validators[i].active) count++;
        }
    }

    // =====================================================================
    // FIBONACCI BLOCK PRODUCTION  (schedule held constant)
    // =====================================================================
    // KEY DIFFERENCE vs FiboChain: in DPoS every active delegate gets an equal
    // round-robin turn at the Fibonacci schedule. In PoS, the NUMBER OF TURNS a
    // validator receives is proportional to its stake weight, so high-stake
    // validators produce disproportionately more blocks. The Fibonacci VALUES
    // are identical; only the frequency of turns differs (the PoS effect).

    struct BlockRecord {
        uint256 validatorId;
        uint256 blockCount;
        uint256 epoch;
        uint256 timestamp;
        bytes32 blockHash;
        bool    pBFTConfirmed;
    }

    BlockRecord[] public blockRecords;

    event BlocksProduced(uint256 indexed validatorId, uint256 count, bytes32 blockHash);

    /// @notice Validator produces Fibonacci-scheduled blocks.
    /// @dev Turn frequency is stake-weighted (PoS): a validator may call this
    ///      a number of times proportional to its share of total stake. The
    ///      per-call block count uses the SAME Fibonacci schedule as FiboChain.
    function produceBlocks(bytes32 _blockHash) external returns (uint256 produced) {
        require(isValidator[msg.sender], "Not a validator");
        uint256 vid = addressToValidator[msg.sender];
        Validator storage v = validators[vid];
        require(v.active, "Validator not active");

        produced = getFib(v.fibIndex);

        blockRecords.push(BlockRecord({
            validatorId:   vid,
            blockCount:    produced,
            epoch:         epochNumber,
            timestamp:     block.timestamp,
            blockHash:     _blockHash,
            pBFTConfirmed: false
        }));

        v.blocksProduced += produced;
        v.fibIndex = (v.fibIndex + 1) % 7;   // cycle 1,1,2,3,5,8,13 (constant)

        emit BlocksProduced(vid, produced, _blockHash);
    }

    /// @notice Stake-weighted production entitlement (PoS turn allocation).
    /// @dev Used by the off-chain simulator to decide how many turns each
    ///      validator gets, proportional to stake. Returns turns out of a
    ///      given total, floored. This is what concentrates production toward
    ///      high-stake validators — the effect we measure against FiboChain.
    function stakeWeightedTurns(uint256 validatorId, uint256 totalTurns)
        external view returns (uint256)
    {
        require(validatorId < validatorCount, "Invalid validator");
        if (totalStaked == 0) return 0;
        return (validators[validatorId].stake * totalTurns) / totalStaked;
    }

    // =====================================================================
    // pBFT CONSENSUS MODULE  (identical — held constant)
    // =====================================================================

    mapping(uint256 => mapping(address => bool)) public pBFTVotes;
    mapping(uint256 => uint256)                  public pBFTVoteCount;

    event pBFTVoteCast(uint256 indexed recordIdx, address voter, uint256 totalVotes);
    event pBFTConfirmed(uint256 indexed recordIdx);

    function castPBFTVote(uint256 recordIdx) external {
        require(isValidator[msg.sender], "Not a validator");
        require(recordIdx < blockRecords.length, "Invalid record");
        require(!pBFTVotes[recordIdx][msg.sender], "Already voted");
        require(!blockRecords[recordIdx].pBFTConfirmed, "Already confirmed");

        pBFTVotes[recordIdx][msg.sender] = true;
        pBFTVoteCount[recordIdx]++;

        emit pBFTVoteCast(recordIdx, msg.sender, pBFTVoteCount[recordIdx]);

        uint256 activeCount = _countActiveValidators();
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
        require(isValidator[msg.sender], "Not a validator");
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
    // KEY DIFFERENCE vs FiboChain: the 61.8/38.2 user/validator split is
    // IDENTICAL. But within the validator share, FiboChain weights by blocks
    // produced under an EQUAL-turn DPoS schedule, whereas here the blocks
    // produced are themselves stake-weighted — so the validator-share
    // distribution inherits PoS stake concentration. Same formula, different
    // input distribution.

    mapping(address => uint256) public pendingRewards;

    event RewardsDistributed(uint256 epoch, uint256 toUsers, uint256 toValidators);
    event RewardClaimed(address indexed recipient, uint256 amount);

    function distributeRewards(address[] calldata userAddresses) external payable onlyOwner {
        require(msg.value == TOTAL_REWARD, "Must send 100 ether");
        require(userAddresses.length > 0, "No users");

        uint256 activeValCount = _countActiveValidators();
        require(activeValCount > 0, "No active validators");

        uint256 toUsers      = (TOTAL_REWARD * USER_SHARE_BPS)     / BPS_DENOMINATOR;
        uint256 toValidators = (TOTAL_REWARD * DELEGATE_SHARE_BPS) / BPS_DENOMINATOR;

        // Users: equal split (identical to FiboChain)
        uint256 perUser = toUsers / userAddresses.length;
        for (uint256 i = 0; i < userAddresses.length; i++) {
            pendingRewards[userAddresses[i]] += perUser;
        }

        // Validators: weighted by blocks produced (which are stake-weighted here)
        uint256 totalBlocks = _totalBlocksThisEpoch();
        if (totalBlocks == 0) {
            uint256 perValidator = toValidators / activeValCount;
            for (uint256 i = 0; i < validatorCount; i++) {
                if (validators[i].active) {
                    pendingRewards[validators[i].addr] += perValidator;
                }
            }
        } else {
            for (uint256 i = 0; i < validatorCount; i++) {
                if (validators[i].active && validators[i].blocksProduced > 0) {
                    uint256 share = (toValidators * validators[i].blocksProduced) / totalBlocks;
                    pendingRewards[validators[i].addr] += share;
                }
            }
        }

        emit RewardsDistributed(epochNumber, toUsers, toValidators);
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
        for (uint256 i = 0; i < validatorCount; i++) {
            total += validators[i].blocksProduced;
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

    /// @notice Mirrors FiboChain's getDelegateInfo so metrics.js can read both
    ///         contracts through one interface (blocksProduced is the metric input).
    function getDelegateInfo(uint256 validatorId) external view returns (
        address addr,
        uint256 stakeOrVotes,
        uint256 blocksProduced,
        uint256 nextFibBlocks,
        bool    active
    ) {
        Validator storage v = validators[validatorId];
        return (v.addr, v.stake, v.blocksProduced, getFib(v.fibIndex), v.active);
    }

    function getSystemStatus() external view returns (
        uint256 epoch,
        uint256 activeValidators,
        uint256 totalBlockRecords,
        uint256 activeTx,
        uint256 reserveTx,
        uint256 remainingActive,
        uint256 remainingReserve
    ) {
        return (
            epochNumber,
            _countActiveValidators(),
            blockRecords.length,
            activeTxCount,
            reserveTxCount,
            ACTIVE_CAPACITY  - activeTxCount,
            RESERVE_CAPACITY - reserveTxCount
        );
    }

    receive() external payable {}
}
