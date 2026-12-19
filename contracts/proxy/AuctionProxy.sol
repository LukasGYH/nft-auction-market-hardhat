// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

/**
 * @title AuctionProxy
 * @notice UUPS 代理合约封装（基于 OpenZeppelin ERC1967Proxy），使 Hardhat 原生编译生成代理 Artifact
 */
contract AuctionProxy is ERC1967Proxy {
    constructor(
        address implementation,
        bytes memory data
    ) ERC1967Proxy(implementation, data) {}
}
