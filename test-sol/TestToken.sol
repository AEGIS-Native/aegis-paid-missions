// SPDX-License-Identifier: UNLICENSED
// A pretend token for LOCAL tests only: balances, allowances, addresses it refuses, and switches that make it lie or call back. Not a token of anything.
pragma solidity 0.8.39;

interface IHooked { function onTokens(address from, uint256 amount) external; }

contract TestToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => bool) public frozen;   // the token refuses to pay to or from this address
    mapping(address => bool) public hooked;   // the token calls this receiver back while paying it (the door for a reentrancy attack)
    uint256 public keepBps;                   // the token keeps a part of every transfer
    bool public sayYesMoveNothing;            // the token answers true and moves nothing
    bool public noReturnValue;                // the token returns nothing at all (an old style some real tokens have)

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function setFrozen(address who, bool on) external { frozen[who] = on; }
    function setHooked(address who, bool on) external { hooked[who] = on; }
    function setKeepBps(uint256 bps) external { keepBps = bps; }
    function setSayYesMoveNothing(bool on) external { sayYesMoveNothing = on; }
    function setNoReturnValue(bool on) external { noReturnValue = on; }

    function transfer(address to, uint256 amount) external returns (bool) { return _answer(_move(msg.sender, to, amount)); }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (allowance[from][msg.sender] < amount) return _answer(false);
        if (!_move(from, to, amount)) return _answer(false);
        allowance[from][msg.sender] -= amount;
        return _answer(true);
    }
    function _move(address from, address to, uint256 amount) private returns (bool) {
        if (frozen[from] || frozen[to] || balanceOf[from] < amount) return false;
        if (sayYesMoveNothing) return true;
        balanceOf[from] -= amount;
        balanceOf[to] += amount - (amount * keepBps) / 10_000;
        if (hooked[to]) IHooked(to).onTokens(from, amount);
        return true;
    }
    function _answer(bool ok) private view returns (bool) {
        if (noReturnValue) { if (!ok) revert("refused"); assembly { return(0, 0) } }
        return ok;
    }
}
