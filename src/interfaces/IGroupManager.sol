// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IGroupManagerEvents {
    event GroupManagerRegistered(
        address indexed tokenAddress,
        uint256 indexed actionId,
        address indexed executor,
        uint256 activationStakeAmount
    );
    event GroupActivated(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 phase,
        uint256 indexed groupId,
        uint256 stakeAmount,
        string description
    );
    event GroupDeactivated(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 phase,
        uint256 indexed groupId,
        uint256 stakeAmount
    );
    event GroupDeactivationCallbackFailed(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 indexed groupId,
        address executor,
        bytes reason
    );
    event GroupDescriptionChanged(
        address indexed tokenAddress,
        uint256 indexed actionId,
        uint256 phase,
        uint256 indexed groupId,
        string description,
        string prevDescription
    );
}

interface IGroupManagerErrors {
    error DescriptionTooLong(
        uint256 actualLength,
        uint256 maxLength
    );
    error GroupAlreadyActivated(
        uint256 groupId
    );
    error GroupNotActive(
        uint256 groupId
    );
    error GroupNotExist(
        uint256 groupId
    );
    error DeactivationLockedInActivatedPhase(
        uint256 groupId,
        uint256 phase
    );
    error PhaseNotStarted(
        uint256 phase,
        uint256 currentPhase
    );
    error NotGroupOwner(
        uint256 groupId
    );
    error InvalidGroupManagerExecutor(
        address tokenAddress,
        uint256 actionId,
        address executor
    );
    error InexactStakeTransfer(
        uint256 expected,
        uint256 actual
    );
    error InsufficientStakeReserve(
        address tokenAddress,
        uint256 required,
        uint256 available
    );
    error InsufficientCallbackGas(
        uint256 requiredGas,
        uint256 availableGas
    );
}

interface IGroupManager is IGroupManagerEvents, IGroupManagerErrors {
    function SUBMIT_ADDRESS() external view returns (address);

    function MEMBER_NFT_ADDRESS() external view returns (address);

    function PHASE_ADDRESS() external view returns (address);

    function registerAction(address tokenAddress, uint256 actionId, uint256 activationStakeAmount) external;

    function actionExecutor(address tokenAddress, uint256 actionId) external view returns (address executor);

    function requiredGroupActivationStakeAmount(address tokenAddress, uint256 actionId)
        external view returns (uint256 activationStakeAmount);

    function activateGroup(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId,
        string calldata description
    ) external;

    function deactivateGroup(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId
    ) external;

    function setGroupDescription(address tokenAddress, uint256 actionId, uint256 groupId, string calldata description)
        external;

    function groupDescription(address tokenAddress, uint256 actionId, uint256 groupId)
        external view returns (string memory);

    function groupDescriptionByPhase(address tokenAddress, uint256 actionId, uint256 groupId, uint256 phase)
        external view returns (string memory);

    function isGroupActive(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId
    ) external view returns (bool);

    function groupActivation(
        address tokenAddress,
        uint256 actionId,
        uint256 groupId
    )
        external
        view
        returns (bool active, uint256 activatedPhase, uint256 deactivatedPhase, address executor);

    function activationStakeByActionId(
        address tokenAddress,
        uint256 actionId
    ) external view returns (uint256);

    function totalActivationStake(
        address tokenAddress
    ) external view returns (uint256);

    function activationStakeByGroupId(
        address tokenAddress,
        uint256 groupId
    ) external view returns (uint256);

    function totalActivationStakeByPhase(
        address tokenAddress,
        uint256 phase
    ) external view returns (uint256);

    function activationStakeByPhaseByGroupId(
        address tokenAddress,
        uint256 phase,
        uint256 groupId
    )
        external
        view
        returns (uint256);

    function activeGroupIds(
        address tokenAddress,
        uint256 actionId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (uint256[] memory groupIds, uint256 totalCount);

    function tokenAddressesByGroupId(
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (address[] memory tokenAddresses, uint256 totalCount);

    function actionIdsByGroupId(
        address tokenAddress,
        uint256 groupId,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (uint256[] memory actionIds, uint256 totalCount);

    function actionIdsWithActiveGroups(
        address tokenAddress,
        uint256 offset,
        uint256 limit,
        bool reverse
    )
        external
        view
        returns (uint256[] memory actionIds, uint256 totalCount);

    function hasActiveGroups(
        address tokenAddress,
        uint256 groupId
    ) external view returns (bool);
}
