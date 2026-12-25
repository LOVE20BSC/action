// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Test} from "@forge-std/Test.sol";
import {DeployAction} from "../script/deploy/DeployAction.s.sol";
import {IGroupMemberRelation} from "../src/interfaces/IGroupMemberRelation.sol";
import {IGroupJoin} from "../src/interfaces/IGroupJoin.sol";

contract DeployActionHarness is DeployAction {
    function validateBindingForTest(bytes4 getter, address expected, address actual) external pure {
        _validateBinding(getter, expected, actual);
    }

    function validateConfigForTest(ActionConfig memory config) external view {
        _validateConfig(config);
    }

    function deployForTest(address mint, address stake)
        external
        returns (DeploymentAddresses memory addrs)
    {
        addrs = _deployContracts(mint);
        _validateDeployment(mint, stake, addrs);
    }

    function validateDeploymentForTest(
        address mint,
        address stake,
        DeploymentAddresses memory addrs
    ) external view {
        _validateDeployment(mint, stake, addrs);
    }
}

contract MockGroupServiceExecutor {
    address public mintAddress;
    address public submitAddress;
    address public voteAddress;
    address public stakeAddress;
    address public memberNFTAddress;
    address public groupActionExecutorAddress;
    address public phaseAddress;

    function set(
        address mint_,
        address submit_,
        address vote_,
        address stake_,
        address memberNFT_,
        address groupActionExecutor_,
        address phase_
    ) external {
        mintAddress = mint_;
        submitAddress = submit_;
        voteAddress = vote_;
        stakeAddress = stake_;
        memberNFTAddress = memberNFT_;
        groupActionExecutorAddress = groupActionExecutor_;
        phaseAddress = phase_;
    }

    function MINT_ADDRESS() external view returns (address) {
        return mintAddress;
    }

    function SUBMIT_ADDRESS() external view returns (address) {
        return submitAddress;
    }

    function VOTE_ADDRESS() external view returns (address) {
        return voteAddress;
    }

    function STAKE_ADDRESS() external view returns (address) {
        return stakeAddress;
    }

    function MEMBER_NFT_ADDRESS() external view returns (address) {
        return memberNFTAddress;
    }

    function GROUP_ACTION_EXECUTOR_ADDRESS() external view returns (address) {
        return groupActionExecutorAddress;
    }

    function PHASE_ADDRESS() external view returns (address) {
        return phaseAddress;
    }
}

contract MockMint {
    address public memberNFTAddress;
    address public phaseAddress;
    address public voteAddress;
    address public submitAddress;
    address public launchAddress;

    function set(address memberNFT_, address phase_, address vote_, address submit_) external {
        memberNFTAddress = memberNFT_;
        phaseAddress = phase_;
        voteAddress = vote_;
        submitAddress = submit_;
    }

    function setLaunchAddress(address launch_) external {
        launchAddress = launch_;
    }

    function MEMBER_NFT_ADDRESS() external view returns (address) {
        return memberNFTAddress;
    }

    function PHASE_ADDRESS() external view returns (address) {
        return phaseAddress;
    }

    function VOTE_ADDRESS() external view returns (address) {
        return voteAddress;
    }

    function SUBMIT_ADDRESS() external view returns (address) {
        return submitAddress;
    }

    function LAUNCH_ADDRESS() external view returns (address) {
        return launchAddress;
    }
}

contract MockLaunch {
    address public pairFactoryAddress;
    address public mintAddress;

    constructor(address pairFactory_) {
        pairFactoryAddress = pairFactory_;
    }

    function setMintAddress(address mintAddress_) external {
        mintAddress = mintAddress_;
    }

    function PAIR_FACTORY_ADDRESS() external view returns (address) {
        return pairFactoryAddress;
    }

    function MINT_ADDRESS() external view returns (address) {
        return mintAddress;
    }
}

contract MockStake {
    address public memberNFTAddress;
    address public phaseAddress;
    address public voteAddress;
    address public launchAddress;
    address public pairFactoryAddress;
    address public routerAddress;

    function set(
        address memberNFT_,
        address phase_,
        address vote_,
        address launch_,
        address pairFactory_,
        address router_
    ) external {
        memberNFTAddress = memberNFT_;
        phaseAddress = phase_;
        voteAddress = vote_;
        launchAddress = launch_;
        pairFactoryAddress = pairFactory_;
        routerAddress = router_;
    }

    function MEMBER_NFT_ADDRESS() external view returns (address) {
        return memberNFTAddress;
    }

    function PHASE_ADDRESS() external view returns (address) {
        return phaseAddress;
    }

    function VOTE_ADDRESS() external view returns (address) {
        return voteAddress;
    }

    function LAUNCH_ADDRESS() external view returns (address) {
        return launchAddress;
    }

    function PAIR_FACTORY_ADDRESS() external view returns (address) {
        return pairFactoryAddress;
    }

    function ROUTER_ADDRESS() external view returns (address) {
        return routerAddress;
    }
}

contract MockVote {
    address public stakeAddress;
    address public submitAddress;
    address public memberNFTAddress;
    address public phaseAddress;
    address public mintAddress;

    function set(address stake_, address submit_, address memberNFT_, address phase_) external {
        stakeAddress = stake_;
        submitAddress = submit_;
        memberNFTAddress = memberNFT_;
        phaseAddress = phase_;
    }

    function setMintAddress(address mintAddress_) external {
        mintAddress = mintAddress_;
    }

    function STAKE_ADDRESS() external view returns (address) {
        return stakeAddress;
    }

    function SUBMIT_ADDRESS() external view returns (address) {
        return submitAddress;
    }

    function MEMBER_NFT_ADDRESS() external view returns (address) {
        return memberNFTAddress;
    }

    function PHASE_ADDRESS() external view returns (address) {
        return phaseAddress;
    }

    function MINT_ADDRESS() external view returns (address) {
        return mintAddress;
    }
}

contract MockSubmit {
    address public stakeAddress;
    address public memberNFTAddress;
    address public phaseAddress;

    function set(address stake_, address memberNFT_, address phase_) external {
        stakeAddress = stake_;
        memberNFTAddress = memberNFT_;
        phaseAddress = phase_;
    }

    function STAKE_ADDRESS() external view returns (address) {
        return stakeAddress;
    }

    function MEMBER_NFT_ADDRESS() external view returns (address) {
        return memberNFTAddress;
    }

    function PHASE_ADDRESS() external view returns (address) {
        return phaseAddress;
    }
}

contract DeployActionTest is Test {
    DeployActionHarness internal deployer;
    address internal memberNFT;
    address internal phase;
    address internal vote;
    address internal submit;
    address internal launch;
    address internal pairFactory;
    address internal router;
    address internal mint;
    address internal stake;

    function setUp() public {
        deployer = new DeployActionHarness();
        memberNFT = makeAddr("memberNFT");
        phase = makeAddr("phase");
        pairFactory = makeAddr("pairFactory");
        router = makeAddr("router");
        launch = address(new MockLaunch(pairFactory));
        vm.etch(memberNFT, hex"00");
        vm.etch(phase, hex"00");
        vm.etch(pairFactory, hex"00");
        vm.etch(router, hex"00");

        vote = address(new MockVote());
        submit = address(new MockSubmit());
        mint = address(new MockMint());
        stake = address(new MockStake());
        MockMint(mint).set(memberNFT, phase, vote, submit);
        MockMint(mint).setLaunchAddress(launch);
        MockStake(stake).set(memberNFT, phase, vote, launch, pairFactory, router);
        MockVote(vote).set(stake, submit, memberNFT, phase);
        MockVote(vote).setMintAddress(mint);
        MockLaunch(launch).setMintAddress(mint);
        MockSubmit(submit).set(stake, memberNFT, phase);
    }

    function testAcceptsValidConfig() public view {
        deployer.validateConfigForTest(_validConfig());
    }

    function testDeploymentBindingMismatchCarriesGetterAndAddresses() public {
        bytes4 getter = bytes4(keccak256("GROUP_MANAGER_ADDRESS()"));
        address expected = makeAddr("expectedManager");
        address actual = makeAddr("actualManager");

        vm.expectRevert(
            abi.encodeWithSelector(DeployAction.DeploymentBindingMismatch.selector, getter, expected, actual)
        );
        deployer.validateBindingForTest(getter, expected, actual);
    }

    function testDeploymentBindingGraph() public {
        DeployAction.ActionConfig memory config = _validConfig();
        DeployAction.DeploymentAddresses memory addrs =
            deployer.deployForTest(config.mint, config.stake);
        require(addrs.lpExecutor != address(0), "lp executor deployed");
        require(addrs.groupJoin != address(0), "group join deployed");
        assertEq(IGroupJoin(addrs.groupJoin).GROUP_MEMBER_RELATION_ADDRESS(), addrs.groupMemberRelation);
        assertEq(IGroupMemberRelation(addrs.groupMemberRelation).GROUP_JOIN_ADDRESS(), addrs.groupJoin);
        require(addrs.groupActionExecutor != address(0), "group action executor deployed");
        require(addrs.groupServiceExecutor != address(0), "group service executor deployed");
    }

    function testRejectsMismatchedRelationWriter() public {
        DeployAction.ActionConfig memory config = _validConfig();
        DeployAction.DeploymentAddresses memory addrs = deployer.deployForTest(config.mint, config.stake);
        address otherJoin = makeAddr("otherJoin");
        bytes4 getter = IGroupMemberRelation.GROUP_JOIN_ADDRESS.selector;
        vm.mockCall(addrs.groupMemberRelation, abi.encodeWithSelector(getter), abi.encode(otherJoin));
        vm.expectRevert(
            abi.encodeWithSelector(DeployAction.DeploymentBindingMismatch.selector, getter, addrs.groupJoin, otherJoin)
        );
        deployer.validateDeploymentForTest(config.mint, config.stake, addrs);
    }

    function testRejectsGroupServicePhaseMismatch() public {
        DeployAction.ActionConfig memory config = _validConfig();
        DeployAction.DeploymentAddresses memory addrs =
            deployer.deployForTest(config.mint, config.stake);

        MockGroupServiceExecutor mismatched = new MockGroupServiceExecutor();
        mismatched.set(
            config.mint,
            MockMint(config.mint).SUBMIT_ADDRESS(),
            MockMint(config.mint).VOTE_ADDRESS(),
            config.stake,
            MockMint(config.mint).MEMBER_NFT_ADDRESS(),
            addrs.groupActionExecutor,
            makeAddr("otherPhase")
        );
        addrs.groupServiceExecutor = address(mismatched);

        vm.expectRevert("GroupServiceExecutor phase mismatch");
        deployer.validateDeploymentForTest(config.mint, config.stake, addrs);
    }

    function testRejectsInvalidChainId() public {
        DeployAction.ActionConfig memory config = _validConfig();
        config.chainId = block.chainid + 1;
        vm.expectRevert("Chain ID mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsNonContractMint() public {
        DeployAction.ActionConfig memory config = _validConfig();
        config.mint = address(0x1234);
        vm.expectRevert("Mint must be a deployed contract");
        deployer.validateConfigForTest(config);
    }

    function testRejectsNonContractStake() public {
        DeployAction.ActionConfig memory config = _validConfig();
        config.stake = address(0x1234);
        vm.expectRevert("Stake must be a deployed contract");
        deployer.validateConfigForTest(config);
    }

    function testRejectsStakeMemberNFTMismatch() public {
        MockStake(stake).set(makeAddr("otherMemberNFT"), phase, vote, launch, pairFactory, router);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Stake memberNFTAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsStakePhaseMismatch() public {
        MockStake(stake).set(memberNFT, makeAddr("otherPhase"), vote, launch, pairFactory, router);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Stake phaseAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsStakeVoteMismatch() public {
        MockStake(stake).set(memberNFT, phase, makeAddr("otherVote"), launch, pairFactory, router);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Stake voteAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsNonContractStakeLaunch() public {
        MockStake(stake).set(memberNFT, phase, vote, makeAddr("eoaLaunch"), pairFactory, router);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Stake launchAddress must be a deployed contract");
        deployer.validateConfigForTest(config);
    }

    function testRejectsStakeLaunchMismatch() public {
        MockStake(stake).set(memberNFT, phase, vote, address(new MockLaunch(pairFactory)), pairFactory, router);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Stake launchAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsLaunchMintMismatch() public {
        MockLaunch(launch).setMintAddress(makeAddr("otherMint"));
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Launch mintAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsVoteMintMismatch() public {
        MockVote(vote).setMintAddress(makeAddr("otherMint"));
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Vote mintAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsStakePairFactoryMismatch() public {
        MockStake(stake).set(memberNFT, phase, vote, launch, address(new MockLaunch(makeAddr("otherFactory"))), router);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Stake pairFactoryAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsNonContractStakePairFactory() public {
        MockStake(stake).set(memberNFT, phase, vote, launch, makeAddr("eoaFactory"), router);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Stake pairFactoryAddress must be a deployed contract");
        deployer.validateConfigForTest(config);
    }

    function testRejectsNonContractStakeRouter() public {
        MockStake(stake).set(memberNFT, phase, vote, launch, pairFactory, makeAddr("eoaRouter"));
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Stake routerAddress must be a deployed contract");
        deployer.validateConfigForTest(config);
    }

    function testRejectsVoteStakeMismatch() public {
        MockVote(vote).set(makeAddr("otherStake"), submit, memberNFT, phase);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Vote stakeAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsSubmitStakeMismatch() public {
        MockSubmit(submit).set(makeAddr("otherStake"), memberNFT, phase);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Submit stakeAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsNonContractMintMemberNFT() public {
        MockMint(mint).set(makeAddr("eoa"), phase, vote, submit);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Mint memberNFTAddress must be a deployed contract");
        deployer.validateConfigForTest(config);
    }

    function testRejectsNonContractMintPhase() public {
        MockMint(mint).set(memberNFT, makeAddr("eoa"), vote, submit);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Mint phaseAddress must be a deployed contract");
        deployer.validateConfigForTest(config);
    }

    function testRejectsNonContractMintVote() public {
        MockMint(mint).set(memberNFT, phase, makeAddr("eoa"), submit);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Mint voteAddress must be a deployed contract");
        deployer.validateConfigForTest(config);
    }

    function testRejectsNonContractMintSubmit() public {
        MockMint(mint).set(memberNFT, phase, vote, makeAddr("eoa"));
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Mint submitAddress must be a deployed contract");
        deployer.validateConfigForTest(config);
    }

    function testRejectsVoteSubmitMismatch() public {
        MockVote(vote).set(stake, makeAddr("otherSubmit"), memberNFT, phase);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Vote submitAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsVoteMemberNFTMismatch() public {
        MockVote(vote).set(stake, submit, makeAddr("otherMemberNFT"), phase);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Vote memberNFTAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsVotePhaseMismatch() public {
        MockVote(vote).set(stake, submit, memberNFT, makeAddr("otherPhase"));
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Vote phaseAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsSubmitMemberNFTMismatch() public {
        MockSubmit(submit).set(stake, makeAddr("otherMemberNFT"), phase);
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Submit memberNFTAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsSubmitPhaseMismatch() public {
        MockSubmit(submit).set(stake, memberNFT, makeAddr("otherPhase"));
        DeployAction.ActionConfig memory config = _validConfig();
        vm.expectRevert("Submit phaseAddress mismatch");
        deployer.validateConfigForTest(config);
    }

    function testRejectsCoreParamsMemberNFTMismatch() public {
        DeployAction.ActionConfig memory config = _validConfig();
        config.expectedMemberNFT = makeAddr("otherCoreMemberNFT");
        vm.expectRevert("Mint memberNFTAddress mismatch with core params");
        deployer.validateConfigForTest(config);
    }

    function testRejectsCoreParamsPhaseMismatch() public {
        DeployAction.ActionConfig memory config = _validConfig();
        config.expectedPhase = makeAddr("otherCorePhase");
        vm.expectRevert("Mint phaseAddress mismatch with core params");
        deployer.validateConfigForTest(config);
    }

    function testRejectsCoreParamsVoteMismatch() public {
        DeployAction.ActionConfig memory config = _validConfig();
        config.expectedVote = makeAddr("otherCoreVote");
        vm.expectRevert("Mint voteAddress mismatch with core params");
        deployer.validateConfigForTest(config);
    }

    function testRejectsCoreParamsSubmitMismatch() public {
        DeployAction.ActionConfig memory config = _validConfig();
        config.expectedSubmit = makeAddr("otherCoreSubmit");
        vm.expectRevert("Mint submitAddress mismatch with core params");
        deployer.validateConfigForTest(config);
    }

    function _validConfig() internal view returns (DeployAction.ActionConfig memory config) {
        config.chainId = block.chainid;
        config.mint = mint;
        config.stake = stake;
        config.expectedMemberNFT = memberNFT;
        config.expectedPhase = phase;
        config.expectedVote = vote;
        config.expectedSubmit = submit;

    }
}
