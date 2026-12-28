const { ethers } = require("hardhat");

async function main() {
  console.log("Deploying HybridConsensus to Sepolia...");

  const [deployer] = await ethers.getSigners();
  console.log("Deploying with account:", deployer.address);
  console.log("Account balance:", (await deployer.provider.getBalance(deployer.address)).toString());

  const HybridConsensus = await ethers.getContractFactory("HybridConsensus");
  const contract = await HybridConsensus.deploy();
  await contract.waitForDeployment();

  const address = await contract.getAddress();
  console.log("HybridConsensus deployed to:", address);
  console.log("Copy this address into your dashboard!");
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
