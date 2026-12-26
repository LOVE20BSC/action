// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Script} from "@forge-std/Script.sol";
import {console2} from "@forge-std/console2.sol";
import {LpExecutor} from "../../src/LpExecutor.sol";
import {GroupActionExecutor} from "../../src/GroupActionExecutor.sol";
import {GroupServiceExecutor} from "../../src/GroupServiceExecutor.sol";
import {GroupManager} from "../../src/GroupManager.sol";
import {GroupJoin} from "../../src/GroupJoin.sol";
import {IGroupJoinExecutor} from "../../src/interfaces/IGroupJoinExecutor.sol";
import {GroupMemberRelation} from "../../src/GroupMemberRelation.sol";
import {ILaunch} from "@core/interfaces/ILaunch.sol";
import {IMint} from "@core/interfaces/IMint.sol";
import {IStake} from "@core/interfaces/IStake.sol";
import {ISubmit} from "@core/interfaces/ISubmit.sol";
import {IVote} from "@core/interfaces/IVote.sol";
import {IGroupActionExecutor} from "../../src/interfaces/IGroupActionExecutor.sol";
import {IGroupManager} from "../../src/interfaces/IGroupManager.sol";
import {IGroupManagerExecutor} from "../../src/interfaces/IGroupManagerExecutor.sol";
import {IGroupMemberRelation} from "../../src/interfaces/IGroupMemberRelation.sol";

contract DeployAction is Script {
    error DeploymentBindingMismatch(
        bytes4 getter,
        address expected,
        address actual
    );

    struct DeploymentAddresses {
        address lpExecutor;
        address groupManager;
        address groupMemberRelation;
        address groupJoin;
        address groupActionExecutor;
        address groupServiceExecutor;
    }

    struct ActionConfig {
        uint256 chainId;
        address mint;
        address stake;
        address expectedMemberNFT;
        address expectedPhase;
        address expectedVote;
        address expectedSubmit;
    }

    function _validateBinding(bytes4 getter, address expected, address actual) internal pure {
        if (actual != expected) {
            revert DeploymentBindingMismatch(getter, expected, actual);
        }
    }

    function run() external returns (DeploymentAddresses memory addrs) {
        ActionConfig memory config = _loadConfig();
        _validateConfig(config);

        vm.startBroadcast();
        addrs = _deployContracts(config.mint);
        vm.stopBroadcast();

        _validateDeployment(config.mint, config.stake, addrs);
        _logDeploymentSummary(addrs);
    }

    function _loadConfig() internal view returns (ActionConfig memory config) {
        config.chainId = vm.envUint("CHAIN_ID");
        config.mint = vm.envAddress("MINT_ADDRESS");
        config.stake = vm.envAddress("STAKE_ADDRESS");
        config.expectedMemberNFT = vm.envAddress("MEMBER_NFT_ADDRESS");
        config.expectedPhase = vm.envAddress("PHASE_ADDRESS");
        config.expectedVote = vm.envAddress("VOTE_ADDRESS");
        config.expectedSubmit = vm.envAddress("SUBMIT_ADDRESS");
    }

    function _validateConfig(ActionConfig memory config) internal view {
        require(block.chainid == config.chainId, "Chain ID mismatch");

        // Runs before startBroadcast(), so a wrong Mint/Stake address fails simulation instead of
        // broadcasting: code-length checks reject EOAs and undeployed contracts, the getter calls
        // revert for contracts that do not implement the interface, and every derived address is
        // code-checked before use. The executors derive submit/vote/stake/memberNFT/phase from
        // Mint, and GroupService derives the same Mint binding from GroupAction.
        require(config.mint.code.length != 0, "Mint must be a deployed contract");
        require(config.stake.code.length != 0, "Stake must be a deployed contract");

        IMint mint = IMint(config.mint);
        IStake stake = IStake(config.stake);
        address memberNFT = mint.MEMBER_NFT_ADDRESS();
        address phase = mint.PHASE_ADDRESS();
        address vote = mint.VOTE_ADDRESS();
        address submit = mint.SUBMIT_ADDRESS();
        require(memberNFT.code.length != 0, "Mint memberNFTAddress must be a deployed contract");
        require(phase.code.length != 0, "Mint phaseAddress must be a deployed contract");
        require(vote.code.length != 0, "Mint voteAddress must be a deployed contract");
        require(submit.code.length != 0, "Mint submitAddress must be a deployed contract");

        // Cross-check Mint's derivation graph against the addresses core recorded before this run.
        // Without it, a contract with code that answers the four getters with self-consistent but
        // wrong addresses would pass both _validateConfig and _validateDeployment, and 21_check.sh
        // would only catch it after the action contracts were broadcast.
        require(
            memberNFT == config.expectedMemberNFT, "Mint memberNFTAddress mismatch with core params"
        );
        require(phase == config.expectedPhase, "Mint phaseAddress mismatch with core params");
        require(vote == config.expectedVote, "Mint voteAddress mismatch with core params");
        require(submit == config.expectedSubmit, "Mint submitAddress mismatch with core params");

        // The Executor's derived values cannot be read back, so align the Stake getters with Mint's
        // derivation graph item by item before deploying.
        require(stake.MEMBER_NFT_ADDRESS() == memberNFT, "Stake memberNFTAddress mismatch");
        require(stake.PHASE_ADDRESS() == phase, "Stake phaseAddress mismatch");
        require(stake.VOTE_ADDRESS() == vote, "Stake voteAddress mismatch");
        address launch = stake.LAUNCH_ADDRESS();
        require(launch.code.length != 0, "Stake launchAddress must be a deployed contract");
        require(launch == mint.LAUNCH_ADDRESS(), "Stake launchAddress mismatch");
        require(ILaunch(launch).MINT_ADDRESS() == config.mint, "Launch mintAddress mismatch");
        require(
            stake.PAIR_FACTORY_ADDRESS().code.length != 0, "Stake pairFactoryAddress must be a deployed contract"
        );
        require(
            ILaunch(launch).PAIR_FACTORY_ADDRESS() == stake.PAIR_FACTORY_ADDRESS(),
            "Stake pairFactoryAddress mismatch"
        );
        require(stake.ROUTER_ADDRESS().code.length != 0, "Stake routerAddress must be a deployed contract");

        require(IVote(vote).STAKE_ADDRESS() == config.stake, "Vote stakeAddress mismatch");
        require(IVote(vote).MINT_ADDRESS() == config.mint, "Vote mintAddress mismatch");
        require(IVote(vote).SUBMIT_ADDRESS() == submit, "Vote submitAddress mismatch");
        require(IVote(vote).MEMBER_NFT_ADDRESS() == memberNFT, "Vote memberNFTAddress mismatch");
        require(IVote(vote).PHASE_ADDRESS() == phase, "Vote phaseAddress mismatch");
        require(ISubmit(submit).STAKE_ADDRESS() == config.stake, "Submit stakeAddress mismatch");
        require(ISubmit(submit).MEMBER_NFT_ADDRESS() == memberNFT, "Submit memberNFTAddress mismatch");
        require(ISubmit(submit).PHASE_ADDRESS() == phase, "Submit phaseAddress mismatch");
    }

    function _deployContracts(address mint)
        internal
        returns (DeploymentAddresses memory addrs)
    {
        addrs.lpExecutor = address(new LpExecutor(mint));
        console2.log("LpExecutor deployed at:", addrs.lpExecutor);

        addrs.groupManager = address(new GroupManager(mint));
        console2.log("GroupManager deployed at:", addrs.groupManager);

        addrs.groupJoin = address(new GroupJoin(addrs.groupManager));
        console2.log("GroupJoin deployed at:", addrs.groupJoin);
        addrs.groupMemberRelation = GroupJoin(addrs.groupJoin).GROUP_MEMBER_RELATION_ADDRESS();
        console2.log("GroupMemberRelation deployed at:", addrs.groupMemberRelation);

        addrs.groupActionExecutor = address(new GroupActionExecutor(mint, addrs.groupJoin));
        console2.log("GroupActionExecutor deployed at:", addrs.groupActionExecutor);

        addrs.groupServiceExecutor = address(new GroupServiceExecutor(addrs.groupActionExecutor));
        console2.log("GroupServiceExecutor deployed at:", addrs.groupServiceExecutor);
    }

    function _validateDeployment(
        address mintAddress,
        address stakeAddress,
        DeploymentAddresses memory addrs
    ) internal view {
        IMint mint = IMint(mintAddress);
        LpExecutor lpExecutor = LpExecutor(addrs.lpExecutor);
        require(lpExecutor.MINT_ADDRESS() == mintAddress, "LpExecutor mint mismatch");
        require(lpExecutor.SUBMIT_ADDRESS() == mint.SUBMIT_ADDRESS(), "LpExecutor submit mismatch");
        require(lpExecutor.VOTE_ADDRESS() == mint.VOTE_ADDRESS(), "LpExecutor vote mismatch");
        require(lpExecutor.STAKE_ADDRESS() == stakeAddress, "LpExecutor stake mismatch");
        require(lpExecutor.MEMBER_NFT_ADDRESS() == mint.MEMBER_NFT_ADDRESS(), "LpExecutor member NFT mismatch");
        require(lpExecutor.PHASE_ADDRESS() == mint.PHASE_ADDRESS(), "LpExecutor phase mismatch");

        GroupActionExecutor groupActionExecutor = GroupActionExecutor(addrs.groupActionExecutor);
        _validateBinding(IGroupJoinExecutor.GROUP_JOIN_ADDRESS.selector, addrs.groupJoin, groupActionExecutor.GROUP_JOIN_ADDRESS());
        address actual = groupActionExecutor.GROUP_MANAGER_ADDRESS();
        _validateBinding(IGroupManagerExecutor.GROUP_MANAGER_ADDRESS.selector, addrs.groupManager, actual);
        actual = groupActionExecutor.GROUP_MEMBER_RELATION_ADDRESS();
        _validateBinding(
            IGroupActionExecutor.GROUP_MEMBER_RELATION_ADDRESS.selector, addrs.groupMemberRelation, actual
        );
        require(groupActionExecutor.MINT_ADDRESS() == mintAddress, "GroupActionExecutor mint mismatch");
        require(groupActionExecutor.SUBMIT_ADDRESS() == mint.SUBMIT_ADDRESS(), "GroupActionExecutor submit mismatch");
        require(groupActionExecutor.VOTE_ADDRESS() == mint.VOTE_ADDRESS(), "GroupActionExecutor vote mismatch");
        require(groupActionExecutor.STAKE_ADDRESS() == stakeAddress, "GroupActionExecutor stake mismatch");
        require(
            groupActionExecutor.MEMBER_NFT_ADDRESS() == mint.MEMBER_NFT_ADDRESS(),
            "GroupActionExecutor member NFT mismatch"
        );
        require(groupActionExecutor.PHASE_ADDRESS() == mint.PHASE_ADDRESS(), "GroupActionExecutor phase mismatch");

        GroupJoin groupJoin = GroupJoin(addrs.groupJoin);
        require(groupJoin.GROUP_MANAGER_ADDRESS() == addrs.groupManager, "GroupJoin manager mismatch");
        require(groupJoin.GROUP_MEMBER_RELATION_ADDRESS() == addrs.groupMemberRelation, "GroupJoin relation mismatch");
        require(groupJoin.MEMBER_NFT_ADDRESS() == mint.MEMBER_NFT_ADDRESS(), "GroupJoin member NFT mismatch");
        require(groupJoin.PHASE_ADDRESS() == mint.PHASE_ADDRESS(), "GroupJoin phase mismatch");
        require(groupJoin.SUBMIT_ADDRESS() == mint.SUBMIT_ADDRESS(), "GroupJoin submit mismatch");

        GroupManager groupManager = GroupManager(addrs.groupManager);
        actual = groupManager.SUBMIT_ADDRESS();
        _validateBinding(IGroupManager.SUBMIT_ADDRESS.selector, mint.SUBMIT_ADDRESS(), actual);
        actual = groupManager.MEMBER_NFT_ADDRESS();
        _validateBinding(IMint.MEMBER_NFT_ADDRESS.selector, mint.MEMBER_NFT_ADDRESS(), actual);
        actual = groupManager.PHASE_ADDRESS();
        _validateBinding(IMint.PHASE_ADDRESS.selector, mint.PHASE_ADDRESS(), actual);

        GroupMemberRelation groupMemberRelation = GroupMemberRelation(addrs.groupMemberRelation);
        actual = groupMemberRelation.GROUP_JOIN_ADDRESS();
        _validateBinding(IGroupMemberRelation.GROUP_JOIN_ADDRESS.selector, addrs.groupJoin, actual);
        actual = groupMemberRelation.GROUP_MANAGER_ADDRESS();
        _validateBinding(IGroupMemberRelation.GROUP_MANAGER_ADDRESS.selector, addrs.groupManager, actual);
        actual = groupMemberRelation.MEMBER_NFT_ADDRESS();
        _validateBinding(IMint.MEMBER_NFT_ADDRESS.selector, mint.MEMBER_NFT_ADDRESS(), actual);
        actual = groupMemberRelation.PHASE_ADDRESS();
        _validateBinding(IMint.PHASE_ADDRESS.selector, mint.PHASE_ADDRESS(), actual);

        GroupServiceExecutor groupServiceExecutor = GroupServiceExecutor(addrs.groupServiceExecutor);
        require(groupServiceExecutor.MINT_ADDRESS() == mintAddress, "GroupServiceExecutor mint mismatch");
        require(groupServiceExecutor.SUBMIT_ADDRESS() == mint.SUBMIT_ADDRESS(), "GroupServiceExecutor submit mismatch");
        require(groupServiceExecutor.VOTE_ADDRESS() == mint.VOTE_ADDRESS(), "GroupServiceExecutor vote mismatch");
        require(groupServiceExecutor.STAKE_ADDRESS() == stakeAddress, "GroupServiceExecutor stake mismatch");
        require(
            groupServiceExecutor.MEMBER_NFT_ADDRESS() == mint.MEMBER_NFT_ADDRESS(),
            "GroupServiceExecutor member NFT mismatch"
        );
        require(groupServiceExecutor.PHASE_ADDRESS() == mint.PHASE_ADDRESS(), "GroupServiceExecutor phase mismatch");
        require(
            groupServiceExecutor.GROUP_ACTION_EXECUTOR_ADDRESS() == addrs.groupActionExecutor,
            "GroupServiceExecutor binding mismatch"
        );
    }

    function _logDeploymentSummary(DeploymentAddresses memory addrs) private pure {
        console2.log("\n=== Deployment Summary ===");
        console2.log("LP_EXECUTOR_ADDRESS=", addrs.lpExecutor);
        console2.log("GROUP_MANAGER_ADDRESS=", addrs.groupManager);
        console2.log("GROUP_MEMBER_RELATION_ADDRESS=", addrs.groupMemberRelation);
        console2.log("GROUP_JOIN_ADDRESS=", addrs.groupJoin);
        console2.log("GROUP_ACTION_EXECUTOR_ADDRESS=", addrs.groupActionExecutor);
        console2.log("GROUP_SERVICE_EXECUTOR_ADDRESS=", addrs.groupServiceExecutor);
    }
}
