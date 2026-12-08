// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IDeployActionErrors {
    error DeploymentBindingMismatch(
        bytes4 getter,
        address expected,
        address actual
    );
}
