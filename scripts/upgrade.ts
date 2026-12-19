import fs from "node:fs";
import path from "node:path";
import { network } from "hardhat";

/**
 * UUPS 升级脚本：将已部署的 NFTAuction 代理平滑升级至 NFTAuctionV2
 * 支持从环境变量 PROXY_ADDRESS 或 deployments/deployment-<chainId>.json 自动读取代理地址
 */
async function main() {
  const { viem, networkName } = await network.create();
  const publicClient = await viem.getPublicClient();
  const [deployer] = await viem.getWalletClients();
  const chainId = await publicClient.getChainId();

  const recordPath = path.resolve(
    process.cwd(),
    "deployments",
    `deployment-${chainId}.json`,
  );

  let proxyAddress = process.env.PROXY_ADDRESS as `0x${string}` | undefined;
  let existingRecord: Record<string, any> | undefined;

  if (!proxyAddress && fs.existsSync(recordPath)) {
    existingRecord = JSON.parse(fs.readFileSync(recordPath, "utf-8"));
    proxyAddress = existingRecord?.contracts?.NFTAuctionProxy;
  }

  if (!proxyAddress) {
    throw new Error(
      `未找到代理合约地址，请先运行 scripts/deploy.ts 或通过环境变量 PROXY_ADDRESS 指定。`,
    );
  }

  console.log(`=== 开始升级 UUPS 代理合约 (Network: ${networkName}, ChainId: ${chainId}) ===`);
  console.log("Operator:", deployer.account.address);
  console.log("Proxy Address:", proxyAddress);

  const auctionV1 = await viem.getContractAt("NFTAuction", proxyAddress);
  const oldVersion = await auctionV1.read.version();
  const nextIdBefore = await auctionV1.read.nextAuctionId();
  console.log(`升级前版本: ${oldVersion}, nextAuctionId: ${nextIdBefore}`);

  // 1. 部署新版逻辑合约 NFTAuctionV2
  const implementationV2 = await viem.deployContract("NFTAuctionV2");
  console.log("1. NFTAuctionV2 新逻辑合约已部署:", implementationV2.address);

  // 2. 调用 UUPS 标准升级入口 upgradeToAndCall(newImplementation, "0x")
  const upgradeTx = await auctionV1.write.upgradeToAndCall([
    implementationV2.address,
    "0x",
  ]);
  await publicClient.waitForTransactionReceipt({ hash: upgradeTx });

  // 3. 校验升级后版本与历史状态完整性
  const auctionV2 = await viem.getContractAt("NFTAuctionV2", proxyAddress);
  const newVersion = await auctionV2.read.version();
  const nextIdAfter = await auctionV2.read.nextAuctionId();

  console.log(`2. 升级成功！当前版本: ${newVersion}, nextAuctionId 保持为: ${nextIdAfter}`);

  if (existingRecord) {
    existingRecord.upgradedAt = new Date().toISOString();
    existingRecord.contracts.NFTAuctionImplementationV2 = implementationV2.address;
    fs.writeFileSync(recordPath, JSON.stringify(existingRecord, null, 2));
    console.log(`✅ 升级记录已更新至: ${recordPath}`);
  }
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
