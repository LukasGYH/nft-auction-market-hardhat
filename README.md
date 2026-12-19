# NFT 拍卖市场（NFT Auction Marketplace）

基于 **Hardhat 3 + Viem + OpenZeppelin + Chainlink Price Feeds** 实现的可升级 NFT 拍卖市场大作业。

## 1. 核心特性

1. **ERC721 标准 NFT 合约（`AuctionNFT.sol`）**
   - 基于 OpenZeppelin `ERC721URIStorage` 与 `Ownable` 实现。
   - 支持 NFT 铸造（`mint`）、元数据 URI 存储、授权与安全转移。
2. **多币种 NFT 托管拍卖（`NFTAuction.sol`）**
   - **创建拍卖**：卖家将 ERC721 NFT 安全托管至拍卖合约，设定起拍美元价与拍卖时长。
   - **跨币种竞价**：同时支持原生 **ETH**（以 `address(0)` 标识）与任意已配置喂价的 **ERC20** 代币（如 6 位精度的 USDC、18 位精度的 DAI）混合出价。
   - **结束与流拍结算**：到期后自动将 NFT 发给最高出价者、扣除手续费后结算资金给卖家；若无人出价则将 NFT 原路退还给卖家；无人出价前卖家也可主动取消。
3. **Chainlink Price Feed 预言机美元折算**
   - 集成 Chainlink `AggregatorV3Interface.latestRoundData()`，包含轮次完整性与正值安全校验。
   - 自动读取预言机小数位（如 8 位）和代币小数位（ETH 18 位 / USDC 6 位 / DAI 18 位），统一折算为 **18 位精度美元价值**（`1 USD = 1e18`）进行公平比价：
     $$\text{usdValue}_{18} = \frac{\text{amount} \times \text{answer} \times 10^{18}}{10^{\text{tokenDecimals} + \text{feedDecimals}}}$$
4. **安全架构最佳实践**
   - **Pull-over-Push 提现退款模式**：出价被超越后，前一位出价者的 ETH/ERC20 记入 `pendingReturns` 待提取账本，由用户主动调用 `withdrawPendingReturn` 提取，彻底杜绝恶意合约拒收 ETH 锁死拍卖的 DoS 攻击。
   - **CEI + 重入锁**：所有外部交互函数挂载 `ReentrancyGuardUpgradeable` 并严格遵循 Checks-Effects-Interactions 顺序。
5. **UUPS 代理合约升级（`NFTAuction` V1 → `NFTAuctionV2`）**
   - 基于 OpenZeppelin `UUPSUpgradeable` + `ERC1967Proxy`（`AuctionProxy.sol`），仅 `owner` 可通过 `_authorizeUpgrade` 执行升级，并预留 `__gap` 存储槽。
   - **V2 升级版（`NFTAuctionV2.sol`）**：在不丢失 V1 任何拍卖状态和资金的前提下，新增 **一口价设置（`setBuyNowPrice`）** 与 **一口价立即买断结算（`buyNow`）** 功能，版本号平滑升级至 `2.0.0`。
6. **额外挑战：动态阶梯手续费**
   - 根据拍卖最终成交的美元金额自动匹配阶梯费率（金额越大费率越优惠，支持管理员调整，硬顶不超过 10%）：
     - 成交额 `< 1,000 USD`：**2.5%**（`250 bps`）
     - `1,000 USD <= 成交额 < 10,000 USD`：**1.5%**（`150 bps`）
     - 成交额 `>= 10,000 USD`：**0.5%**（`50 bps`）

---

## 2. 项目目录结构

```text
nft-auction-market/
├── contracts/
│   ├── AuctionNFT.sol             # ERC721 NFT 合约（铸造、元数据、转移）
│   ├── NFTAuction.sol             # 核心拍卖市场 V1（Chainlink 比价 + 动态手续费 + UUPS）
│   ├── NFTAuctionV2.sol           # UUPS 升级版 V2（新增一口价立即买断功能）
│   ├── proxy/
│   │   └── AuctionProxy.sol       # ERC1967 UUPS 代理合约封装
│   └── mocks/
│       ├── MockERC20.sol          # 支持自定义精度的测试 ERC20（USDC/DAI）
│       └── MockV3Aggregator.sol   # 本地 Chainlink Price Feed 模拟合约
├── scripts/
│   ├── deploy.ts                  # 部署脚本（自动适配本地 Mock 与 Sepolia 官方预言机）
│   └── upgrade.ts                 # UUPS 升级脚本（V1 -> V2 并校验历史状态保留）
├── test/
│   └── NFTAuction.test.ts         # 完整单元测试与集成测试套件
├── hardhat.config.ts              # Hardhat 3 配置文件（含 Sepolia 与 Etherscan 验证配置）
├── package.json                   # 项目依赖与快捷脚本
├── tsconfig.json                  # TypeScript 配置
└── README.md                      # 项目说明与操作文档
```

---

## 3. 快速开始（安装、编译与测试）

进入项目目录后执行：

```bash
cd nft-auction-market

# 1. 安装依赖
npm install

# 2. 编译全部合约
npx hardhat build

# 3. 运行单元测试与集成测试
npx hardhat test
```

*(如需查看测试覆盖率或 Gas 统计，可在测试命令后追加 `--coverage` 或 `--gas-stats`。)*

---

## 4. 部署与合约升级步骤

### 4.1 配置测试网密钥（Hardhat 3 加密 Keystore）

```bash
npx hardhat keystore set SEPOLIA_RPC_URL
npx hardhat keystore set SEPOLIA_PRIVATE_KEY
npx hardhat keystore set ETHERSCAN_API_KEY
```

### 4.2 部署至本地网络或 Sepolia 测试网

```bash
# 本地模拟环境部署（自动部署 Mock 预言机与 Mock USDC）
npm run deploy:local

# 部署到 Sepolia 测试网（自动绑定 Sepolia Chainlink 官方 ETH/USD 与 USDC/USD Price Feeds）
npm run deploy:sepolia
```

部署完成后，所有合约地址会自动保存在 `deployments/deployment-<chainId>.json` 中。

**Sepolia 默认使用的 Chainlink 官方喂价地址：**
- `ETH / USD`: `0x694AA1769357215DE4FAC081bf1f309aDC325306`
- `USDC / USD`: `0xA2F78ab2355fe2f984D808B5CeE7FD0A93D5270E`

### 4.3 执行 UUPS 合约升级（V1 → V2）

```bash
# 自动读取 deployments/deployment-11155111.json 中的代理地址并升级至 NFTAuctionV2
npm run upgrade:sepolia
```

### 4.4 区块浏览器开源验证

```bash
# 验证 NFT 合约
npx hardhat verify --network sepolia <AuctionNFT地址> "MetaNode Auction NFT" "MANFT"

# 验证 V1 / V2 逻辑合约
npx hardhat verify --network sepolia <NFTAuction逻辑合约地址>
npx hardhat verify --network sepolia <NFTAuctionV2逻辑合约地址>
```

---

## 5. 提交信息登记模板

部署与测试运行后，可将结果填入下表随作业一起提交：

| 合约 / 项目项 | Sepolia 部署地址 / 结果 |
| :--- | :--- |
| `AuctionNFT` (ERC721) | `待部署后填写 (见 deployments/deployment-11155111.json)` |
| `AuctionProxy` (UUPS 代理主入口) | `待部署后填写` |
| `NFTAuction` (V1 逻辑合约) | `待部署后填写` |
| `NFTAuctionV2` (V2 升级逻辑合约) | `待升级后填写` |
| 单元测试与集成测试场景 | 覆盖代理初始化保护、多精度预言机换算、ETH/ERC20 交叉竞价、Pull 退款、流拍/取消、三档动态手续费结算、UUPS 权限与状态无损升级 |
