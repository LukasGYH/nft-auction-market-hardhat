// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {NFTAuction} from "./NFTAuction.sol";

/**
 * @title NFTAuctionV2
 * @notice UUPS 升级版拍卖市场（V2）
 * @dev 在完整保留 V1 所有拍卖状态、资金与配置的前提下，新增：
 *  - 一口价设置（setBuyNowPrice）与一口价立即买断成交（buyNow）功能
 *  - 升级版本号标识（version() -> "2.0.0"）
 */
contract NFTAuctionV2 is NFTAuction {
    /// @notice V2 新增状态变量：auctionId => 一口价美元金额（18 位精度，0 表示未设置一口价）
    mapping(uint256 => uint256) public buyNowPricesUsd;

    event BuyNowPriceUpdated(uint256 indexed auctionId, uint256 buyNowPriceUsd);
    event AuctionBoughtNow(
        uint256 indexed auctionId,
        address indexed buyer,
        address paymentToken,
        uint256 amount,
        uint256 usdValue
    );

    error InvalidBuyNowPrice();
    error BuyNowNotEnabled(uint256 auctionId);
    error PaymentBelowBuyNowPrice(uint256 paidUsd, uint256 buyNowPriceUsd);

    /**
     * @notice 卖家为进行中的拍卖设置或更新美元一口价
     * @param auctionId 拍卖 ID
     * @param buyNowPriceUsd 一口价美元金额（18 位精度，必须高于起拍价与当前最高出价）
     */
    function setBuyNowPrice(uint256 auctionId, uint256 buyNowPriceUsd) external {
        Auction storage auction = _getActiveAuction(auctionId);
        if (msg.sender != auction.seller) revert NotAuctionSeller();
        if (block.timestamp >= auction.endTime) revert AuctionAlreadyEnded(auctionId);
        if (buyNowPriceUsd <= auction.startPriceUsd || buyNowPriceUsd <= auction.highestBidUsd) {
            revert InvalidBuyNowPrice();
        }

        buyNowPricesUsd[auctionId] = buyNowPriceUsd;
        emit BuyNowPriceUpdated(auctionId, buyNowPriceUsd);
    }

    /**
     * @notice 买家以 ETH 或 ERC20 按不低于一口价的美元金额立即买断并结算拍卖
     */
    function buyNow(
        uint256 auctionId,
        address paymentToken,
        uint256 amount
    ) external payable nonReentrant {
        Auction storage auction = _getActiveAuction(auctionId);
        if (block.timestamp >= auction.endTime) revert AuctionAlreadyEnded(auctionId);
        if (msg.sender == auction.seller) revert SellerCannotBid();

        uint256 targetUsd = buyNowPricesUsd[auctionId];
        if (targetUsd == 0) revert BuyNowNotEnabled(auctionId);

        _collectBidPayment(paymentToken, amount);

        uint256 paidUsd = getUsdValue(paymentToken, amount);
        if (paidUsd < targetUsd) {
            revert PaymentBelowBuyNowPrice(paidUsd, targetUsd);
        }

        // 若此前已有其他最高出价者，先将其资金安全转入待提取账本
        if (auction.highestBidder != address(0)) {
            _queuePendingReturn(
                auction.highestBidder,
                auction.paymentToken,
                auction.highestBidAmount
            );
        }

        auction.paymentToken = paymentToken;
        auction.highestBidAmount = amount;
        auction.highestBidUsd = paidUsd;
        auction.highestBidder = msg.sender;

        emit AuctionBoughtNow(auctionId, msg.sender, paymentToken, amount, paidUsd);

        // 立即结算转移 NFT 与分发资金
        _settleAuction(auctionId);
    }

    /**
     * @notice 升级后的合约版本号
     */
    function version() public pure override returns (string memory) {
        return "2.0.0";
    }
}
