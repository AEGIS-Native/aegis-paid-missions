// SPDX-License-Identifier: UNLICENSED
// Paid Missions escrow v1. Local chain only: no testnet, no mainnet, no real key, no real token; not deployed anywhere.
// It implements the model (model/escrow-model.mjs) as an immutable contract. What is proven about it is what test-sol/ proves on a local in-process chain,
// and nothing more: it has had no independent audit.
pragma solidity 0.8.39;

/// One immutable escrow for ONE token. No owner, no admin, no pause, no upgrade, no rescue, no fee setter: there is no privileged function in this contract.
contract MissionEscrow {
    // ---- the three constants; nobody can change them ----
    address public immutable token;
    address public immutable feeRecipient;
    uint16 public immutable feeCapBps;

    uint256 private constant BPS = 10_000;
    uint256 private constant MAX_WINDOW = 365 days;
    bytes32 private constant DOMAIN_TYPEHASH = keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant TERMS_TYPEHASH = keccak256(
        "Terms(address buyer,address worker,uint256 amount,uint16 feeBps,bytes32 termsHash,uint64 fundBy,uint64 submitBy,uint32 reviewWindow,address arbiter,uint32 arbiterWindow,uint16 fallbackBps,uint256 salt)"
    );
    bytes32 private constant SETTLE_TYPEHASH = keccak256("Settle(bytes32 dealId,bytes32 artifactHash,uint16 workerBps,uint64 deadline)");
    bytes4 private constant ERC1271_MAGIC = 0x1626ba7e;
    uint256 private constant HALF_ORDER = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    enum State { None, Funded, Submitted, Disputed, Closed }

    /// What the two parties agree on. The worker signs it (EIP-712); the buyer agrees by funding it. `arbiter` zero = no arbiter.
    struct Terms {
        address buyer; address worker; uint256 amount; uint16 feeBps; bytes32 termsHash; uint64 fundBy; uint64 submitBy; uint32 reviewWindow;
        address arbiter; uint32 arbiterWindow; uint16 fallbackBps; uint256 salt;
    }
    /// What an exit needs, kept on chain so that every exit works with the deal id alone (the Hub may be down). Five slots.
    struct Deal {
        address buyer; uint64 submitBy; uint32 reviewWindow;                    // slot 1
        address worker; uint64 clock; uint16 feeBps;                            // slot 2: clock = time of the last submit, or of the dispute
        address arbiter; uint32 arbiterWindow; uint16 fallbackBps; State state;  // slot 3
        uint256 amount;                                                          // slot 4
        bytes32 artifactHash;                                                    // slot 5
    }

    mapping(bytes32 => Deal) private deals;
    mapping(address => uint256) public credits;
    uint256 private entered = 1;

    event Funded(bytes32 indexed id, address indexed buyer, address indexed worker, uint256 amount, bytes32 termsHash);
    event Submitted(bytes32 indexed id, bytes32 artifactHash);
    event Disputed(bytes32 indexed id);
    event Closed(bytes32 indexed id, bytes32 why, uint256 toWorker, uint256 fee, uint256 toBuyer);
    event Credited(address indexed who, uint256 amount);
    event Withdrawn(address indexed who, uint256 amount);

    error Reentered(); error BadTerms(); error BadParty(); error BadArbiter(); error BadTime(); error Exists(); error BadSignature(); error TransferFailed();
    error AmountNotReceived(); error NotOpen(); error NotBuyer(); error NotWorker(); error NotArbiter(); error BadState(); error TooLate(); error BadHash();
    error OtherArtifact(); error BadSplit(); error NotDue(); error NoCredit();

    modifier oneCall() { if (entered != 1) revert Reentered(); entered = 2; _; entered = 1; }

    constructor(address token_, address feeRecipient_, uint16 feeCapBps_) {
        if (token_.code.length == 0 || feeRecipient_ == address(0) || feeCapBps_ > BPS) revert BadTerms();
        token = token_; feeRecipient = feeRecipient_; feeCapBps = feeCapBps_;
    }

    // ---- ids and digests: the chain and this contract are inside every one, so nothing signed for another chain or contract fits here ----
    function domainSeparator() public view returns (bytes32) {
        return keccak256(abi.encode(DOMAIN_TYPEHASH, keccak256("AEGIS Mission Escrow"), keccak256("1"), block.chainid, address(this)));
    }
    function dealId(Terms calldata t) public view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(TERMS_TYPEHASH, t.buyer, t.worker, t.amount, t.feeBps, t.termsHash, t.fundBy, t.submitBy, t.reviewWindow,
            t.arbiter, t.arbiterWindow, t.fallbackBps, t.salt));
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator(), structHash));
    }
    function settleDigest(bytes32 id, bytes32 artifactHash, uint16 workerBps, uint64 deadline) public view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator(), keccak256(abi.encode(SETTLE_TYPEHASH, id, artifactHash, workerBps, deadline))));
    }

    /// One deal as it stands (state None when the id is unknown). Everything an exit needs is here; a reader needs nothing from the Hub.
    function deal(bytes32 id) external view returns (Deal memory) { return deals[id]; }

    // ---- the calls ----
    function fund(Terms calldata t, bytes calldata workerSig) external oneCall returns (bytes32 id) {
        if (msg.sender != t.buyer) revert NotBuyer();
        if (t.amount == 0 || t.feeBps > feeCapBps || t.fallbackBps >= BPS) revert BadTerms();
        if (t.buyer == t.worker || t.worker == address(0) || t.buyer == feeRecipient || t.worker == feeRecipient || t.buyer == address(this) || t.worker == address(this)) revert BadParty();
        if (t.arbiter == t.buyer || t.arbiter == t.worker || t.arbiter == feeRecipient || t.arbiter == address(this)) revert BadArbiter();
        if (block.timestamp > t.fundBy || t.fundBy >= t.submitBy || t.submitBy > block.timestamp + MAX_WINDOW) revert BadTime();
        if (t.reviewWindow == 0 || t.reviewWindow > MAX_WINDOW || t.arbiterWindow > MAX_WINDOW) revert BadTime();
        if (t.arbiter == address(0) ? t.arbiterWindow != 0 : t.arbiterWindow == 0) revert BadTime();
        id = dealId(t);
        if (deals[id].state != State.None) revert Exists();
        if (!_verifySig(t.worker, id, workerSig)) revert BadSignature();
        deals[id] = Deal({ buyer: t.buyer, submitBy: t.submitBy, reviewWindow: t.reviewWindow, worker: t.worker, clock: 0, feeBps: t.feeBps,
            arbiter: t.arbiter, arbiterWindow: t.arbiterWindow, fallbackBps: t.fallbackBps, state: State.Funded, amount: t.amount, artifactHash: bytes32(0) });
        uint256 before = _balance();
        _call(abi.encodeWithSelector(0x23b872dd, t.buyer, address(this), t.amount)); // transferFrom; reverts with TransferFailed
        if (_balance() - before != t.amount) revert AmountNotReceived(); // a token that keeps a part, or says yes and moves nothing
        emit Funded(id, t.buyer, t.worker, t.amount, t.termsHash);
    }

    function submit(bytes32 id, bytes32 artifactHash) external oneCall {
        Deal storage d = _open(id);
        if (msg.sender != d.worker) revert NotWorker();
        if (d.state != State.Funded && d.state != State.Submitted) revert BadState();
        if (block.timestamp > d.submitBy) revert TooLate();
        if (artifactHash == bytes32(0)) revert BadHash();
        d.state = State.Submitted; d.artifactHash = artifactHash; d.clock = uint64(block.timestamp);
        emit Submitted(id, artifactHash);
    }

    /// The buyer pays for the delivery the buyer names, not for one swapped in just before.
    function accept(bytes32 id, bytes32 artifactHash) external oneCall {
        Deal storage d = _open(id);
        if (msg.sender != d.buyer) revert NotBuyer();
        if (d.state != State.Submitted && d.state != State.Disputed) revert BadState();
        if (artifactHash != d.artifactHash) revert OtherArtifact();
        _close(id, d, BPS, "accept");
    }

    function dispute(bytes32 id) external oneCall {
        Deal storage d = _open(id);
        if (msg.sender != d.buyer) revert NotBuyer();
        if (d.state != State.Submitted) revert BadState();
        if (block.timestamp > uint256(d.clock) + d.reviewWindow) revert TooLate();
        if (d.arbiter == address(0)) { _close(id, d, d.fallbackBps, "dispute-no-arbiter"); return; }
        d.state = State.Disputed; d.clock = uint64(block.timestamp);
        emit Disputed(id);
    }

    /// The arbiter both parties named can only move the split between those two.
    function resolve(bytes32 id, uint16 workerBps) external oneCall {
        Deal storage d = _open(id);
        if (d.state != State.Disputed) revert BadState();
        if (msg.sender != d.arbiter) revert NotArbiter();
        if (block.timestamp > uint256(d.clock) + d.arbiterWindow) revert TooLate();
        if (workerBps > BPS) revert BadSplit();
        _close(id, d, workerBps, "resolve");
    }

    function release(bytes32 id) external oneCall {
        Deal storage d = _open(id);
        if (msg.sender != d.worker) revert NotWorker();
        _close(id, d, 0, "release");
    }

    /// Both parties signed this split of this deal's current submission before `deadline`. Anyone may bring the two signatures.
    function settle(bytes32 id, bytes32 artifactHash, uint16 workerBps, uint64 deadline, bytes calldata buyerSig, bytes calldata workerSig) external oneCall {
        Deal storage d = _open(id);
        if (block.timestamp > deadline) revert TooLate();
        if (artifactHash != d.artifactHash) revert OtherArtifact();
        if (workerBps > BPS) revert BadSplit();
        bytes32 digest = settleDigest(id, artifactHash, workerBps, deadline);
        if (!_verifySig(d.buyer, digest, buyerSig) || !_verifySig(d.worker, digest, workerSig)) revert BadSignature();
        _close(id, d, workerBps, "settle");
    }

    /// Anyone may advance a deal whose clock has run out.
    /// Buyer silence never auto-pays in full: it escalates to the arbiter (or uses the pre-signed fallback split when no arbiter is named).
    function poke(bytes32 id) external oneCall {
        Deal storage d = _open(id);
        if (d.state == State.Funded && block.timestamp > d.submitBy) { _close(id, d, 0, "no-delivery"); return; }
        if (d.state == State.Submitted && block.timestamp > uint256(d.clock) + d.reviewWindow) {
            if (d.arbiter != address(0)) {
                d.state = State.Disputed;
                d.clock = uint64(block.timestamp);
                emit Disputed(id);
            } else {
                _close(id, d, d.fallbackBps, "buyer-silent-fallback");
            }
            return;
        }
        if (d.state == State.Disputed && block.timestamp > uint256(d.clock) + d.arbiterWindow) { _close(id, d, d.fallbackBps, "arbiter-silent"); return; }
        revert NotDue();
    }

    function withdraw() external oneCall {
        uint256 amount = credits[msg.sender];
        if (amount == 0) revert NoCredit();
        credits[msg.sender] = 0;
        _call(abi.encodeWithSelector(0xa9059cbb, msg.sender, amount)); // transfer; reverts with TransferFailed, and the credit is back
        emit Withdrawn(msg.sender, amount);
    }

    // ---- inside ----
    function _open(bytes32 id) private view returns (Deal storage d) {
        d = deals[id];
        if (d.state == State.None || d.state == State.Closed) revert NotOpen();
    }

    /// The one place money leaves a deal. State first, payments after. A payment the token refuses becomes that party's credit, so one frozen side cannot hold the other's money.
    function _close(bytes32 id, Deal storage d, uint256 workerBps, bytes32 why) private {
        uint256 workerPart = (d.amount * workerBps) / BPS;
        uint256 fee = (workerPart * d.feeBps) / BPS;
        uint256 toWorker = workerPart - fee;
        uint256 toBuyer = d.amount - workerPart;
        (address worker, address buyer) = (d.worker, d.buyer);
        d.state = State.Closed;
        emit Closed(id, why, toWorker, fee, toBuyer);
        _pay(worker, toWorker); _pay(feeRecipient, fee); _pay(buyer, toBuyer);
    }

    function _pay(address to, uint256 amount) private {
        if (amount == 0) return;
        (bool ok, bytes memory ret) = token.call(abi.encodeWithSelector(0xa9059cbb, to, amount));
        if (ok && (ret.length == 0 || (ret.length == 32 && abi.decode(ret, (bool))))) return;
        credits[to] += amount;
        emit Credited(to, amount);
        // TO PROVE on the contract: a caller who gives too little gas can turn a payment into a credit (never into a loss). Decide a floor of gas or accept it.
    }

    function _call(bytes memory data) private {
        (bool ok, bytes memory ret) = token.call(data);
        if (!ok || !(ret.length == 0 || (ret.length == 32 && abi.decode(ret, (bool))))) revert TransferFailed();
    }

    function _balance() private view returns (uint256) {
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeWithSelector(0x70a08231, address(this)));
        if (!ok || ret.length != 32) revert TransferFailed();
        return abi.decode(ret, (uint256));
    }

    /// Verifies either an EOA signature (65 bytes, low s, v 27/28) or an ERC-1271 contract-wallet signature.
    function _verifySig(address account, bytes32 digest, bytes calldata sig) private view returns (bool) {
        if (account == address(0)) return false;
        if (account.code.length > 0) {
            (bool ok, bytes memory ret) = account.staticcall(abi.encodeWithSelector(ERC1271_MAGIC, digest, sig));
            return ok && ret.length == 32 && bytes4(ret) == ERC1271_MAGIC;
        }
        return _signer(digest, sig) == account;
    }

    /// A plain key's signature: 65 bytes, low s, v 27 or 28.
    function _signer(bytes32 digest, bytes calldata sig) private pure returns (address) {
        if (sig.length != 65) return address(0);
        bytes32 r = bytes32(sig[0:32]); bytes32 s = bytes32(sig[32:64]); uint8 v = uint8(sig[64]);
        if (uint256(s) > HALF_ORDER || (v != 27 && v != 28)) return address(0);
        return ecrecover(digest, v, r, s);
    }
}
