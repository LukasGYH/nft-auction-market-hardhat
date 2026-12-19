# Hardhat 3 课程版：NFT 拍卖

这是独立练习副本。Solidity 合约保持原样，原作业目录没有改动；没有复制部署记录、私钥或环境变量文件。

- `npm test`：运行 Mocha + Chai + Ethers 测试。推荐先看 `test/NFTAuction.test.ts` 的 fixture 和「托管 NFT、跨币种竞价、主动领取退款」。
- `npm run ignition:local`：在进程内模拟链运行 `ignition/modules/AuctionLocal.ts`，部署 NFT、Mock 喂价、代币、V1 和代理并注册喂价。退出后这条链的状态不会保留。
- 原版 Viem 测试放在 `study-reference/NFTAuction.viem.ts`，不参与 Mocha 测试发现。
- `scripts/deploy.ts` 和 `scripts/upgrade.ts` 保留原样，Viem 插件仅为这些脚本保留。这次没有运行 Sepolia 脚本。
