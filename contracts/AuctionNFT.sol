// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721URIStorage} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title AuctionNFT
 * @notice 标准 ERC721 NFT 合约，支持元数据 URI、公开/指定地址铸造与安全转移
 */
contract AuctionNFT is ERC721URIStorage, Ownable {
    uint256 private _nextTokenId;

    event NFTMinted(address indexed to, uint256 indexed tokenId, string tokenURI);

    constructor(
        string memory name_,
        string memory symbol_
    ) ERC721(name_, symbol_) Ownable(msg.sender) {
        _nextTokenId = 1;
    }

    /**
     * @notice 铸造新的 NFT（任何创作者均可铸造自己的 NFT 用于上架拍卖）
     * @param to 接收者地址
     * @param uri NFT 元数据链接（如 ipfs://...）
     * @return tokenId 新铸造的 Token ID
     */
    function mint(address to, string calldata uri) external returns (uint256 tokenId) {
        tokenId = _nextTokenId++;
        _safeMint(to, tokenId);
        _setTokenURI(tokenId, uri);
        emit NFTMinted(to, tokenId, uri);
    }

    /**
     * @notice 查询下一个将被铸造的 Token ID
     */
    function nextTokenId() external view returns (uint256) {
        return _nextTokenId;
    }

    /**
     * @notice 查询当前已铸造的 NFT 总量
     */
    function totalMinted() external view returns (uint256) {
        return _nextTokenId - 1;
    }
}
