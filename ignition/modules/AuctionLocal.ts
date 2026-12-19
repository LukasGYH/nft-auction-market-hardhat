import { buildModule } from "@nomicfoundation/hardhat-ignition/modules";

// 本地练习：只用 Mock 数据，不需要 Sepolia、RPC 密钥或真实钱包。
export default buildModule("AuctionLocal", (m) => {
  const owner = m.getAccount(0);
  const nft = m.contract("AuctionNFT", ["Course Auction NFT", "COURSE"]);
  const ethFeed = m.contract("MockV3Aggregator", [8, 3000_00000000n, "ETH / USD"], {
    id: "EthUsdFeed",
  });
  const usdc = m.contract("MockERC20", ["Mock USD Coin", "mUSDC", 6]);
  const usdcFeed = m.contract("MockV3Aggregator", [8, 1_00000000n, "USDC / USD"], {
    id: "UsdcUsdFeed",
  });

  const implementation = m.contract("NFTAuction");
  const init = m.encodeFunctionCall(implementation, "initialize", [owner, ethFeed, owner]);
  const proxy = m.contract("AuctionProxy", [implementation, init]);
  const auction = m.contractAt("NFTAuction", proxy, { id: "AuctionAtProxy" });
  m.call(auction, "setPriceFeed", [usdc, usdcFeed], { from: owner });

  return { nft, implementation, proxy, auction, ethFeed, usdc, usdcFeed };
});
