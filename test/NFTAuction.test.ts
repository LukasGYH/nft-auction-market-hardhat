import { expect } from "chai";
import { describe, it } from "mocha";
import { network } from "hardhat";

const { ethers, networkHelpers } = await network.create();
const { parseEther, parseUnits, ZeroAddress } = ethers;
const HOUR = 3600;
const USD = (n: number) => BigInt(n) * 10n ** 18n;
const mine = async (tx: Promise<{ wait(): Promise<unknown> }>) => (await tx).wait();

async function deployMarketFixture() {
  const [owner, seller, alice, bob, feeRecipient] = await ethers.getSigners();
  const nft = await ethers.deployContract("AuctionNFT", ["Auction NFT", "ANFT"]);
  const ethFeed = await ethers.deployContract("MockV3Aggregator", [8, 3000_00000000n, "ETH / USD"]);
  const usdc = await ethers.deployContract("MockERC20", ["Mock USDC", "USDC", 6]);
  const usdcFeed = await ethers.deployContract("MockV3Aggregator", [8, 1_00000000n, "USDC / USD"]);
  const dai = await ethers.deployContract("MockERC20", ["Mock DAI", "DAI", 18]);
  const daiFeed = await ethers.deployContract("MockV3Aggregator", [8, 1_00000000n, "DAI / USD"]);
  const implementation = await ethers.deployContract("NFTAuction");
  const initialization = implementation.interface.encodeFunctionData("initialize", [
    owner.address, await ethFeed.getAddress(), feeRecipient.address,
  ]);
  const proxy = await ethers.deployContract("AuctionProxy", [await implementation.getAddress(), initialization]);
  const proxyAddress = await proxy.getAddress();
  const auction = await ethers.getContractAt("NFTAuction", proxyAddress);
  const nftAddress = await nft.getAddress();
  const usdcAddress = await usdc.getAddress();
  const daiAddress = await dai.getAddress();

  await mine(auction.setPriceFeed(usdcAddress, await usdcFeed.getAddress()));
  await mine(auction.setPriceFeed(daiAddress, await daiFeed.getAddress()));
  await mine(nft.mint(seller.address, "ipfs://nft-metadata-1.json"));
  await mine(nft.connect(seller).setApprovalForAll(proxyAddress, true));
  for (const signer of [alice, bob]) {
    await mine(usdc.mint(signer.address, parseUnits("50000", 6)));
    await mine(usdc.connect(signer).approve(proxyAddress, parseUnits("50000", 6)));
  }
  await mine(dai.mint(bob.address, parseUnits("50000", 18)));
  await mine(dai.connect(bob).approve(proxyAddress, parseUnits("50000", 18)));
  return { owner, seller, alice, bob, feeRecipient, nft, usdc, ethFeed, auction, proxyAddress, nftAddress, usdcAddress, daiAddress };
}

describe("NFTAuctionMarket（Mocha、Chai、Ethers）", function () {
  it("通过代理初始化并拒绝重复初始化", async function () {
    const { auction, owner, ethFeed, feeRecipient } = await networkHelpers.loadFixture(deployMarketFixture);
    expect(await auction.version()).to.equal("1.0.0");
    expect(await auction.owner()).to.equal(owner.address);
    expect(await auction.feeRecipient()).to.equal(feeRecipient.address);
    await expect(auction.initialize(owner.address, await ethFeed.getAddress(), feeRecipient.address))
      .to.be.revertedWithCustomError(auction, "InvalidInitialization");
  });

  it("统一换算 ETH、USDC、DAI 的美元精度并拒绝无效喂价", async function () {
    const { auction, usdcAddress, daiAddress, ethFeed } = await networkHelpers.loadFixture(deployMarketFixture);
    expect(await auction.getUsdValue(ZeroAddress, parseEther("1.5"))).to.equal(USD(4500));
    expect(await auction.getUsdValue(usdcAddress, parseUnits("3200", 6))).to.equal(USD(3200));
    expect(await auction.getUsdValue(daiAddress, parseUnits("850", 18))).to.equal(USD(850));
    await mine(ethFeed.updateAnswer(0n));
    await expect(auction.getUsdValue(ZeroAddress, parseEther("1")))
      .to.be.revertedWithCustomError(auction, "InvalidOraclePrice");
  });

  it("托管 NFT、跨币种竞价、主动领取退款", async function () {
    // Arrange：部署测试环境，卖家上架。
    const { auction, nft, proxyAddress, nftAddress, usdcAddress, seller, alice, bob } =
      await networkHelpers.loadFixture(deployMarketFixture);
    await mine(auction.connect(seller).createAuction(nftAddress, 1n, USD(2500), HOUR));
    expect(await nft.ownerOf(1n)).to.equal(proxyAddress);
    const aliceAuction = auction.connect(alice);
    const bobAuction = auction.connect(bob);
    const half = parseEther("0.5");
    const one = parseEther("1");
    await expect(aliceAuction.placeBid(1n, ZeroAddress, half, { value: half }))
      .to.be.revertedWithCustomError(auction, "BidBelowStartPrice");
    // Act：Alice 先出价，Bob 用另一种币出更高价。
    await mine(aliceAuction.placeBid(1n, ZeroAddress, one, { value: one }));
    await expect(bobAuction.placeBid(1n, usdcAddress, parseUnits("2900", 6)))
      .to.be.revertedWithCustomError(auction, "BidNotHighEnough");
    await mine(bobAuction.placeBid(1n, usdcAddress, parseUnits("3500", 6)));
    // Assert：核对最高价和上一位的退款。
    const info = await auction.getAuction(1n);
    expect(info.highestBidder).to.equal(bob.address);
    expect(info.paymentToken).to.equal(usdcAddress);
    expect(info.highestBidUsd).to.equal(USD(3500));
    expect(await auction.pendingReturns(alice.address, ZeroAddress)).to.equal(one);
    await expect(aliceAuction.withdrawPendingReturn(ZeroAddress)).to.changeEtherBalance(ethers, alice, one);
    expect(await auction.pendingReturns(alice.address, ZeroAddress)).to.equal(0n);
  });

  it("无人出价时取消或到期流拍，NFT 回到卖家", async function () {
    const { auction, nft, nftAddress, seller } = await networkHelpers.loadFixture(deployMarketFixture);
    const sell = auction.connect(seller);
    await mine(sell.createAuction(nftAddress, 1n, USD(500), HOUR));
    await mine(sell.cancelAuction(1n));
    expect(await nft.ownerOf(1n)).to.equal(seller.address);
    await mine(sell.createAuction(nftAddress, 1n, USD(500), HOUR));
    await networkHelpers.time.increase(HOUR + 1);
    await mine(auction.endAuction(2n));
    expect(await nft.ownerOf(1n)).to.equal(seller.address);
  });

  it("三档动态费率、到期检查和 USDC 分账", async function () {
    const { auction, nft, usdc, nftAddress, usdcAddress, seller, bob, feeRecipient } =
      await networkHelpers.loadFixture(deployMarketFixture);
    for (const [usd, bps] of [[500, 250n], [4000, 150n], [15000, 50n]] as const) {
      const [, actual] = await auction.calculateDynamicFee(1000n, USD(usd));
      expect(actual).to.equal(bps);
    }
    await mine(auction.connect(seller).createAuction(nftAddress, 1n, USD(2000), HOUR));
    await mine(auction.connect(bob).placeBid(1n, usdcAddress, parseUnits("12000", 6)));
    await expect(auction.endAuction(1n)).to.be.revertedWithCustomError(auction, "AuctionStillActive");
    await networkHelpers.time.increase(HOUR + 1);
    await mine(auction.endAuction(1n));
    expect(await nft.ownerOf(1n)).to.equal(bob.address);
    expect(await usdc.balanceOf(feeRecipient.address)).to.equal(parseUnits("60", 6));
    expect(await usdc.balanceOf(seller.address)).to.equal(parseUnits("11940", 6));
  });

  it("只有 owner 能升级，V1 出价保留，V2 一口价可用", async function () {
    const { auction, proxyAddress, nft, usdc, nftAddress, usdcAddress, owner, seller, alice, bob, feeRecipient } =
      await networkHelpers.loadFixture(deployMarketFixture);
    await mine(auction.connect(seller).createAuction(nftAddress, 1n, USD(2000), HOUR));
    const one = parseEther("1");
    await mine(auction.connect(alice).placeBid(1n, ZeroAddress, one, { value: one }));
    const implementation = await ethers.deployContract("NFTAuctionV2");
    const newAddress = await implementation.getAddress();
    await expect(auction.connect(alice).upgradeToAndCall(newAddress, "0x"))
      .to.be.revertedWithCustomError(auction, "OwnableUnauthorizedAccount");
    await mine(auction.connect(owner).upgradeToAndCall(newAddress, "0x"));
    const upgraded = await ethers.getContractAt("NFTAuctionV2", proxyAddress);
    expect(await upgraded.version()).to.equal("2.0.0");
    const preserved = await upgraded.getAuction(1n);
    expect(preserved.highestBidder).to.equal(alice.address);
    expect(preserved.highestBidUsd).to.equal(USD(3000));
    await mine(upgraded.connect(seller).setBuyNowPrice(1n, USD(5000)));
    await mine(upgraded.connect(bob).buyNow(1n, usdcAddress, parseUnits("5000", 6)));
    expect(await nft.ownerOf(1n)).to.equal(bob.address);
    expect(await upgraded.pendingReturns(alice.address, ZeroAddress)).to.equal(one);
    expect(await usdc.balanceOf(feeRecipient.address)).to.equal(parseUnits("75", 6));
    expect(await usdc.balanceOf(seller.address)).to.equal(parseUnits("4925", 6));
  });
});
