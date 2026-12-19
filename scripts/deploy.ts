import fs from "node:fs";
import path from "node:path";
import { encodeFunctionData, zeroAddress } from "viem";
import { network } from "hardhat";

/**
 * Chainlink Sepolia 官方 Price Feed 地址
 * 参考：https://docs.chain.link/data-feeds/price-feeds/addresses?network=ethereum&page=1#sepolia-testnet
 */
const SEPOLIA_FEEDS = {
  ETH_USD: "0x694AA1769357215DE4FAC081bf1f309aDC325306" as const,
  USDC_USD: "0xA2F78ab2355fe2f984D808B5CeE7FD0A93D5270E" as const,
  // Sepolia 官方测试 USDC 地址（也可通过环境变量自定义 ERC20）
  USDC_TOKEN: "0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238" as const,
};

async function main() {
  const { viem, networkName } = await network.create();
  const publicClient = await viem.getPublicClient();
  const [deployer] = await viem.getWalletClients();
  const chainId = await publicClient.getChainId();

  console.log(`=== 开始部署 NFT 拍卖市场 (Network: ${networkName}, ChainId: ${chainId}) ===`);
  console.log("Deployer:", deployer.account.address);

  // 1. 部署 ERC721 NFT 合约
  const auctionNft = await viem.deployContract("AuctionNFT", [
    "MetaNode Auction NFT",
    "MANFT",
  ]);
  console.log("1. AuctionNFT 已部署:", auctionNft.address);

  // 2. 准备 Chainlink Price Feed（Sepolia 使用真实预言机；本地网自动部署 Mock 预言机与 Mock USDC）
  let ethUsdFeedAddress: `0x${string}`;
  let erc20TokenAddress: `0x${string}`;
  let erc20UsdFeedAddress: `0x${string}`;

  if (chainId === 11155111) {
    ethUsdFeedAddress = SEPOLIA_FEEDS.ETH_USD;
    erc20TokenAddress = (process.env.ERC20_TOKEN_ADDRESS as `0x${string}`) || SEPOLIA_FEEDS.USDC_TOKEN;
    erc20UsdFeedAddress = (process.env.ERC20_USD_FEED as `0x${string}`) || SEPOLIA_FEEDS.USDC_USD;
    console.log("2. 使用 Sepolia Chainlink 官方 Price Feeds:");
    console.log("   - ETH/USD :", ethUsdFeedAddress);
    console.log("   - USDC/USD:", erc20UsdFeedAddress);
  } else {
    const mockEthFeed = await viem.deployContract("MockV3Aggregator", [
      8,
      3000_00000000n, // $3,000.00 (8 decimals)
      "ETH / USD",
    ]);
    const mockUsdc = await viem.deployContract("MockERC20", [
      "Mock USD Coin",
      "mUSDC",
      6,
    ]);
    const mockUsdcFeed = await viem.deployContract("MockV3Aggregator", [
      8,
      1_00000000n, // $1.00 (8 decimals)
      "USDC / USD",
    ]);

    ethUsdFeedAddress = mockEthFeed.address;
    erc20TokenAddress = mockUsdc.address;
    erc20UsdFeedAddress = mockUsdcFeed.address;
    console.log("2. 本地模拟环境已部署 Mock 预言机与代币:");
    console.log("   - Mock ETH/USD Feed :", ethUsdFeedAddress);
    console.log("   - Mock USDC (6 dec) :", erc20TokenAddress);
    console.log("   - Mock USDC/USD Feed:", erc20UsdFeedAddress);
  }

  // 3. 部署 NFTAuction V1 逻辑合约（Implementation）
  const implementationV1 = await viem.deployContract("NFTAuction");
  console.log("3. NFTAuction V1 逻辑合约已部署:", implementationV1.address);

  // 4. 编码 initialize 初始化调用数据并部署 UUPS 代理合约（AuctionProxy）
  const initData = encodeFunctionData({
    abi: implementationV1.abi,
    functionName: "initialize",
    args: [
      deployer.account.address, // initialOwner
      ethUsdFeedAddress,        // ETH/USD feed
      deployer.account.address, // feeRecipient
    ],
  });

  const proxy = await viem.deployContract("AuctionProxy", [
    implementationV1.address,
    initData,
  ]);
  console.log("4. UUPS 代理合约 (对外交互入口) 已部署:", proxy.address);

  // 5. 通过代理地址挂载 NFTAuction ABI 并注册 ERC20 (USDC) 的 Chainlink 价格源
  const auctionMarket = await viem.getContractAt("NFTAuction", proxy.address);
  const setFeedHash = await auctionMarket.write.setPriceFeed([
    erc20TokenAddress,
    erc20UsdFeedAddress,
  ]);
  await publicClient.waitForTransactionReceipt({ hash: setFeedHash });

  const currentVersion = await auctionMarket.read.version();
  console.log("5. ERC20 喂价注册完成，当前市场版本:", currentVersion);

  // 6. 保存部署记录，供升级脚本（scripts/upgrade.ts）和文档提交直接读取
  const deploymentsDir = path.resolve(process.cwd(), "deployments");
  fs.mkdirSync(deploymentsDir, { recursive: true });
  const recordPath = path.join(deploymentsDir, `deployment-${chainId}.json`);
  const record = {
    network: networkName,
    chainId,
    deployedAt: new Date().toISOString(),
    deployer: deployer.account.address,
    contracts: {
      AuctionNFT: auctionNft.address,
      NFTAuctionProxy: proxy.address,
      NFTAuctionImplementationV1: implementationV1.address,
      EthUsdPriceFeed: ethUsdFeedAddress,
      Erc20Token: erc20TokenAddress,
      Erc20UsdPriceFeed: erc20UsdFeedAddress,
      NativeEthTokenKey: zeroAddress,
    },
  };
  fs.writeFileSync(recordPath, JSON.stringify(record, null, 2));
  console.log(`\n✅ 部署完成！部署信息已写入: ${recordPath}`);
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
