// scripts/deploy.js
// Run with: npx hardhat run scripts/deploy.js --network sepolia

const { ethers } = require("hardhat");

async function main() {
  const [deployer] = await ethers.getSigners();

  console.log("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━");
  console.log("  DeTickets — Deploying to network...");
  console.log("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━");
  console.log(`  Deployer : ${deployer.address}`);
  console.log(
    `  Balance  : ${ethers.formatEther(
      await ethers.provider.getBalance(deployer.address)
    )} ETH`
  );

  // Platform fee = 5% (500 basis points)
  const PLATFORM_FEE_BPS = 500;

  const DeTickets = await ethers.getContractFactory("EventTicketPlatform");
  const contract = await DeTickets.deploy(PLATFORM_FEE_BPS);
  await contract.waitForDeployment();

  const address = await contract.getAddress();

  console.log("\n  ✅ Contract deployed!");
  console.log(`  Address       : ${address}`);
  console.log(`  Platform fee  : ${PLATFORM_FEE_BPS / 100}%`);
  console.log(
    `\n  View on Etherscan: https://sepolia.etherscan.io/address/${address}`
  );
  console.log(
    `  View on OpenSea : https://testnets.opensea.io/assets/sepolia/${address}`
  );
  console.log("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n");

  // Save address to a file so the test script can pick it up automatically
  const fs = require("fs");
  const output = { contractAddress: address, deployer: deployer.address };
  fs.writeFileSync("deployed.json", JSON.stringify(output, null, 2));
  console.log('  deployed.json saved — test script will use this automatically.\n');
}

main().catch((err) => {
  console.error(err);
  process.exitCode = 1;
});
