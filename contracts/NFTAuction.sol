// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";

/**
 * @title NFTAuction
 * @notice 基于 UUPS 可升级模式的 NFT 拍卖市场（V1）
 * @dev 核心特性：
 *  1. 支持任意 ERC721 NFT 托管上架拍卖
 *  2. 支持原生 ETH（address(0)）与多种 ERC20 代币混合竞价
 *  3. 集成 Chainlink Price Feeds 将不同精度的 ETH / ERC20 统一换算为 18 位美元价值比价
 *  4. 采用 Pull-over-Push 提现退款模式防止恶意合约拒收款项导致的 DoS 与重入攻击
 *  5. 支持按拍卖成交美元金额自动分档的动态阶梯手续费（额外挑战）
 */
contract NFTAuction is
    Initializable,
    UUPSUpgradeable,
    OwnableUpgradeable,
    ReentrancyGuardUpgradeable,
    IERC721Receiver
{
    using SafeERC20 for IERC20;

    // ============ 常量 ============
    uint256 public constant BPS_DENOMINATOR = 10_000; // 100% = 10000 bps
    uint256 public constant MAX_FEE_BPS = 1_000;      // 手续费硬顶 10%，保护用户资产
    uint256 public constant MIN_DURATION = 60;        // 最短拍卖时长 60 秒

    // ============ 数据结构 ============
    struct Auction {
        address seller;            // 卖家地址
        address nftContract;       // NFT 合约地址
        uint256 tokenId;           // NFT Token ID
        uint256 startTime;         // 开始时间戳
        uint256 endTime;           // 结束时间戳
        uint256 startPriceUsd;     // 起拍价（18 位精度美元，1 USD = 1e18）
        address paymentToken;      // 当前最高出价使用的币种（address(0) 表示 ETH）
        uint256 highestBidAmount;  // 当前最高出价的原始代币数量
        uint256 highestBidUsd;     // 当前最高出价折合美元（18 位精度）
        address highestBidder;     // 当前最高出价者
        bool ended;                // 是否已结束（成交或取消）
    }

    struct FeeTierConfig {
        uint256 tier1ThresholdUsd; // 第一档与第二档分界线（如 1,000 USD = 1000e18）
        uint256 tier2ThresholdUsd; // 第二档与第三档分界线（如 10,000 USD = 10000e18）
        uint16 tier1FeeBps;        // < tier1ThresholdUsd 的费率（如 250 = 2.5%）
        uint16 tier2FeeBps;        // [tier1, tier2) 的费率（如 150 = 1.5%）
        uint16 tier3FeeBps;        // >= tier2ThresholdUsd 的费率（如 50 = 0.5%）
    }

    // ============ 状态变量 ============
    uint256 public nextAuctionId;
    address public feeRecipient;
    FeeTierConfig public feeConfig;

    /// @notice paymentToken => Chainlink Price Feed（address(0) 代表 ETH/USD）
    mapping(address => AggregatorV3Interface) public priceFeeds;

    /// @notice auctionId => Auction 详情
    mapping(uint256 => Auction) public auctions;

    /// @notice 出价被超越或转账回退时的待提取资金：user => paymentToken => amount
    mapping(address => mapping(address => uint256)) public pendingReturns;

    // ============ 事件 ============
    event PriceFeedUpdated(address indexed token, address indexed feed);
    event FeeRecipientUpdated(address indexed newRecipient);
    event FeeTiersUpdated(
        uint256 tier1ThresholdUsd,
        uint256 tier2ThresholdUsd,
        uint16 tier1FeeBps,
        uint16 tier2FeeBps,
        uint16 tier3FeeBps
    );
    event AuctionCreated(
        uint256 indexed auctionId,
        address indexed seller,
        address indexed nftContract,
        uint256 tokenId,
        uint256 startPriceUsd,
        uint256 startTime,
        uint256 endTime
    );
    event BidPlaced(
        uint256 indexed auctionId,
        address indexed bidder,
        address indexed paymentToken,
        uint256 amount,
        uint256 usdValue
    );
    event AuctionEnded(
        uint256 indexed auctionId,
        address indexed winner,
        address paymentToken,
        uint256 finalAmount,
        uint256 finalUsdValue,
        uint256 feeAmount
    );
    event AuctionCancelled(uint256 indexed auctionId);
    event PendingReturnQueued(address indexed user, address indexed paymentToken, uint256 amount);
    event PendingReturnWithdrawn(address indexed user, address indexed paymentToken, uint256 amount);

    // ============ 自定义错误 ============
    error InvalidAddress();
    error InvalidDuration();
    error InvalidStartPrice();
    error InvalidFeeConfig();
    error UnsupportedPaymentToken(address token);
    error InvalidOraclePrice(address token);
    error AuctionNotFound(uint256 auctionId);
    error AuctionAlreadyEnded(uint256 auctionId);
    error AuctionStillActive(uint256 auctionId);
    error SellerCannotBid();
    error NotAuctionSeller();
    error AuctionHasBids();
    error InvalidBidPayment();
    error BidBelowStartPrice(uint256 bidUsd, uint256 startPriceUsd);
    error BidNotHighEnough(uint256 bidUsd, uint256 highestBidUsd);
    error NothingToWithdraw();
    error EthTransferFailed();

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /**
     * @notice UUPS 代理初始化函数（替代构造函数）
     * @param initialOwner 管理员地址（拥有升级与配置权限）
     * @param ethUsdFeed Chainlink ETH/USD 喂价合约地址
     * @param feeRecipient_ 平台手续费接收地址
     */
    function initialize(
        address initialOwner,
        address ethUsdFeed,
        address feeRecipient_
    ) external initializer {
        if (initialOwner == address(0) || ethUsdFeed == address(0) || feeRecipient_ == address(0)) {
            revert InvalidAddress();
        }

        __Ownable_init(initialOwner);
        __ReentrancyGuard_init();
        __UUPSUpgradeable_init();

        nextAuctionId = 1;
        feeRecipient = feeRecipient_;
        priceFeeds[address(0)] = AggregatorV3Interface(ethUsdFeed);

        // 默认动态阶梯手续费：<$1,000 收 2.5%，$1,000~$10,000 收 1.5%，>=$10,000 收 0.5%
        feeConfig = FeeTierConfig({
            tier1ThresholdUsd: 1_000 * 1e18,
            tier2ThresholdUsd: 10_000 * 1e18,
            tier1FeeBps: 250,
            tier2FeeBps: 150,
            tier3FeeBps: 50
        });

        emit PriceFeedUpdated(address(0), ethUsdFeed);
        emit FeeRecipientUpdated(feeRecipient_);
    }

    // ============ 管理员配置 ============

    /**
     * @notice 设置或更新代币的 Chainlink USD 价格预言机（address(0) 表示 ETH）
     */
    function setPriceFeed(address token, address feed) external onlyOwner {
        if (feed == address(0)) revert InvalidAddress();
        priceFeeds[token] = AggregatorV3Interface(feed);
        emit PriceFeedUpdated(token, feed);
    }

    /**
     * @notice 更新平台手续费接收地址
     */
    function setFeeRecipient(address newRecipient) external onlyOwner {
        if (newRecipient == address(0)) revert InvalidAddress();
        feeRecipient = newRecipient;
        emit FeeRecipientUpdated(newRecipient);
    }

    /**
     * @notice 更新动态阶梯手续费配置
     */
    function setFeeTiers(
        uint256 tier1ThresholdUsd,
        uint256 tier2ThresholdUsd,
        uint16 tier1FeeBps,
        uint16 tier2FeeBps,
        uint16 tier3FeeBps
    ) external onlyOwner {
        if (
            tier1ThresholdUsd == 0 ||
            tier2ThresholdUsd <= tier1ThresholdUsd ||
            tier1FeeBps > MAX_FEE_BPS ||
            tier2FeeBps > MAX_FEE_BPS ||
            tier3FeeBps > MAX_FEE_BPS
        ) {
            revert InvalidFeeConfig();
        }

        feeConfig = FeeTierConfig({
            tier1ThresholdUsd: tier1ThresholdUsd,
            tier2ThresholdUsd: tier2ThresholdUsd,
            tier1FeeBps: tier1FeeBps,
            tier2FeeBps: tier2FeeBps,
            tier3FeeBps: tier3FeeBps
        });

        emit FeeTiersUpdated(
            tier1ThresholdUsd,
            tier2ThresholdUsd,
            tier1FeeBps,
            tier2FeeBps,
            tier3FeeBps
        );
    }

    // ============ Chainlink 价格换算与动态手续费计算 ============

    /**
     * @notice 使用 Chainlink Price Feed 将指定数量的 ETH 或 ERC20 折算为 18 位精度美元（1 USD = 1e18）
     * @param paymentToken 支付代币地址（address(0) 为原生 ETH）
     * @param amount 代币原始数量
     * @return usdValue18 折算后的美元金额（18 位小数）
     */
    function getUsdValue(
        address paymentToken,
        uint256 amount
    ) public view returns (uint256 usdValue18) {
        AggregatorV3Interface feed = priceFeeds[paymentToken];
        if (address(feed) == address(0)) revert UnsupportedPaymentToken(paymentToken);

        (
            uint80 roundId,
            int256 answer,
            ,
            uint256 updatedAt,
            uint80 answeredInRound
        ) = feed.latestRoundData();

        if (answer <= 0 || updatedAt == 0 || answeredInRound < roundId) {
            revert InvalidOraclePrice(paymentToken);
        }

        uint8 feedDecimals = feed.decimals();
        uint8 tokenDecimals = paymentToken == address(0)
            ? 18
            : IERC20Metadata(paymentToken).decimals();

        usdValue18 = (amount * uint256(answer) * 1e18) / (10 ** (tokenDecimals + feedDecimals));
    }

    /**
     * @notice 根据拍卖成交美元价值动态计算平台手续费（额外挑战：大额低费率阶梯）
     * @param rawAmount 成交币种原始数量
     * @param usdValue18 成交美元价值（18 位精度）
     * @return feeAmount 应扣除的原始币种手续费数量
     * @return appliedBps 实际命中的费率（基点）
     */
    function calculateDynamicFee(
        uint256 rawAmount,
        uint256 usdValue18
    ) public view returns (uint256 feeAmount, uint16 appliedBps) {
        FeeTierConfig memory cfg = feeConfig;
        if (usdValue18 < cfg.tier1ThresholdUsd) {
            appliedBps = cfg.tier1FeeBps;
        } else if (usdValue18 < cfg.tier2ThresholdUsd) {
            appliedBps = cfg.tier2FeeBps;
        } else {
            appliedBps = cfg.tier3FeeBps;
        }
        feeAmount = (rawAmount * appliedBps) / BPS_DENOMINATOR;
    }

    // ============ 核心拍卖流程 ============

    /**
     * @notice 创建拍卖并将卖家的 NFT 安全托管至拍卖合约
     * @param nftContract ERC721 合约地址
     * @param tokenId NFT Token ID
     * @param startPriceUsd 起拍美元价（18 位精度，例如 $100 传 100e18）
     * @param duration 拍卖持续秒数（至少 60 秒）
     */
    function createAuction(
        address nftContract,
        uint256 tokenId,
        uint256 startPriceUsd,
        uint256 duration
    ) external nonReentrant returns (uint256 auctionId) {
        if (nftContract == address(0)) revert InvalidAddress();
        if (startPriceUsd == 0) revert InvalidStartPrice();
        if (duration < MIN_DURATION) revert InvalidDuration();

        auctionId = nextAuctionId++;
        uint256 startTime = block.timestamp;
        uint256 endTime = startTime + duration;

        auctions[auctionId] = Auction({
            seller: msg.sender,
            nftContract: nftContract,
            tokenId: tokenId,
            startTime: startTime,
            endTime: endTime,
            startPriceUsd: startPriceUsd,
            paymentToken: address(0),
            highestBidAmount: 0,
            highestBidUsd: 0,
            highestBidder: address(0),
            ended: false
        });

        IERC721(nftContract).safeTransferFrom(msg.sender, address(this), tokenId);

        emit AuctionCreated(
            auctionId,
            msg.sender,
            nftContract,
            tokenId,
            startPriceUsd,
            startTime,
            endTime
        );
    }

    /**
     * @notice 使用 ETH 或已支持喂价的 ERC20 出价
     * @param auctionId 拍卖 ID
     * @param paymentToken 支付币种（ETH 传 address(0)，ERC20 传代币合约地址）
     * @param amount 出价数量（若为 ETH 必须等于 msg.value）
     */
    function placeBid(
        uint256 auctionId,
        address paymentToken,
        uint256 amount
    ) external payable virtual nonReentrant {
        Auction storage auction = _getActiveAuction(auctionId);
        if (block.timestamp >= auction.endTime) revert AuctionAlreadyEnded(auctionId);
        if (msg.sender == auction.seller) revert SellerCannotBid();

        _collectBidPayment(paymentToken, amount);

        uint256 bidUsd = getUsdValue(paymentToken, amount);
        if (auction.highestBidder == address(0)) {
            if (bidUsd < auction.startPriceUsd) {
                revert BidBelowStartPrice(bidUsd, auction.startPriceUsd);
            }
        } else {
            if (bidUsd <= auction.highestBidUsd) {
                revert BidNotHighEnough(bidUsd, auction.highestBidUsd);
            }
            // 将上一位最高出价者的资金记入待提取账本（Pull 模式防 DoS）
            _queuePendingReturn(
                auction.highestBidder,
                auction.paymentToken,
                auction.highestBidAmount
            );
        }

        auction.paymentToken = paymentToken;
        auction.highestBidAmount = amount;
        auction.highestBidUsd = bidUsd;
        auction.highestBidder = msg.sender;

        emit BidPlaced(auctionId, msg.sender, paymentToken, amount, bidUsd);
    }

    /**
     * @notice 拍卖到期后结束并结算（任何人均可触发）
     */
    function endAuction(uint256 auctionId) external nonReentrant {
        Auction storage auction = _getActiveAuction(auctionId);
        if (block.timestamp < auction.endTime) revert AuctionStillActive(auctionId);

        _settleAuction(auctionId);
    }

    /**
     * @notice 无人出价前，卖家可取消拍卖并取回托管的 NFT
     */
    function cancelAuction(uint256 auctionId) external nonReentrant {
        Auction storage auction = _getActiveAuction(auctionId);
        if (msg.sender != auction.seller) revert NotAuctionSeller();
        if (auction.highestBidder != address(0)) revert AuctionHasBids();

        auction.ended = true;
        IERC721(auction.nftContract).safeTransferFrom(
            address(this),
            auction.seller,
            auction.tokenId
        );

        emit AuctionCancelled(auctionId);
    }

    /**
     * @notice 提取被超越出价或结算兜底的待退回资金（Pull 模式）
     * @param paymentToken 要提取的币种（address(0) 为 ETH）
     */
    function withdrawPendingReturn(address paymentToken) external nonReentrant {
        uint256 amount = pendingReturns[msg.sender][paymentToken];
        if (amount == 0) revert NothingToWithdraw();

        // 严守 CEI：先清零账本，再执行外部转账
        pendingReturns[msg.sender][paymentToken] = 0;

        if (paymentToken == address(0)) {
            (bool ok, ) = msg.sender.call{value: amount}("");
            if (!ok) revert EthTransferFailed();
        } else {
            IERC20(paymentToken).safeTransfer(msg.sender, amount);
        }

        emit PendingReturnWithdrawn(msg.sender, paymentToken, amount);
    }

    /**
     * @notice 获取完整结构化拍卖详情
     */
    function getAuction(uint256 auctionId) external view returns (Auction memory) {
        return auctions[auctionId];
    }

    /**
     * @notice 当前合约版本号（方便验证 UUPS 升级）
     */
    function version() public pure virtual returns (string memory) {
        return "1.0.0";
    }

    // ============ 内部辅助函数（供子类升级扩展复用） ============

    function _getActiveAuction(uint256 auctionId) internal view returns (Auction storage auction) {
        auction = auctions[auctionId];
        if (auction.seller == address(0)) revert AuctionNotFound(auctionId);
        if (auction.ended) revert AuctionAlreadyEnded(auctionId);
    }

    function _collectBidPayment(address paymentToken, uint256 amount) internal {
        if (amount == 0) revert InvalidBidPayment();
        if (paymentToken == address(0)) {
            if (msg.value != amount) revert InvalidBidPayment();
        } else {
            if (msg.value != 0) revert InvalidBidPayment();
            IERC20(paymentToken).safeTransferFrom(msg.sender, address(this), amount);
        }
    }

    function _queuePendingReturn(address user, address paymentToken, uint256 amount) internal {
        if (amount == 0) return;
        pendingReturns[user][paymentToken] += amount;
        emit PendingReturnQueued(user, paymentToken, amount);
    }

    function _settleAuction(uint256 auctionId) internal {
        Auction storage auction = auctions[auctionId];
        auction.ended = true;

        if (auction.highestBidder == address(0)) {
            // 流拍：NFT 原路退回卖家
            IERC721(auction.nftContract).safeTransferFrom(
                address(this),
                auction.seller,
                auction.tokenId
            );
            emit AuctionEnded(auctionId, address(0), address(0), 0, 0, 0);
            return;
        }

        (uint256 feeAmount, ) = calculateDynamicFee(
            auction.highestBidAmount,
            auction.highestBidUsd
        );
        uint256 sellerProceeds = auction.highestBidAmount - feeAmount;

        // 1. 将 NFT 转移给最高出价者
        IERC721(auction.nftContract).safeTransferFrom(
            address(this),
            auction.highestBidder,
            auction.tokenId
        );

        // 2. 发放平台手续费与卖家所得（若 ETH 接收方拒收则自动转入 pendingReturns 兜底，防止卡死结算）
        _payout(feeRecipient, auction.paymentToken, feeAmount);
        _payout(auction.seller, auction.paymentToken, sellerProceeds);

        emit AuctionEnded(
            auctionId,
            auction.highestBidder,
            auction.paymentToken,
            auction.highestBidAmount,
            auction.highestBidUsd,
            feeAmount
        );
    }

    function _payout(address recipient, address paymentToken, uint256 amount) internal {
        if (amount == 0) return;
        if (paymentToken == address(0)) {
            (bool ok, ) = recipient.call{value: amount}("");
            if (!ok) {
                _queuePendingReturn(recipient, address(0), amount);
            }
        } else {
            IERC20(paymentToken).safeTransfer(recipient, amount);
        }
    }

    /**
     * @notice UUPS 升级权限校验：仅合约 Owner 可授权升级
     */
    function _authorizeUpgrade(address newImplementation) internal override onlyOwner {}

    /**
     * @notice 支持 safeTransferFrom 安全接收 ERC721 NFT
     */
    function onERC721Received(
        address,
        address,
        uint256,
        bytes calldata
    ) external pure override returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }

    /// @dev 预留存储槽位，保证未来版本升级添加变量时不会发生存储冲突
    uint256[40] private __gap;
}
