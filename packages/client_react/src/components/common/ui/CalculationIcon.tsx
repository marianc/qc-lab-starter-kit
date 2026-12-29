import React from 'react';
import styles from './CalculationIcon.module.css';

const CalculationIcon: React.FC = () => (
  <span className={styles.calcIcon} title="Calculated" aria-label="Calculated">
    <svg
      width="16"
      height="16"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth="2"
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
    >
      <rect x="4" y="2" width="16" height="20" rx="2" />
      <line x1="8" y1="6" x2="16" y2="6" />
      <line x1="8" y1="11" x2="10" y2="11" />
      <line x1="14" y1="11" x2="16" y2="11" />
      <line x1="8" y1="15" x2="10" y2="15" />
      <line x1="14" y1="15" x2="16" y2="15" />
      <line x1="8" y1="19" x2="10" y2="19" />
      <line x1="14" y1="19" x2="16" y2="19" />
    </svg>
  </span>
);

export default CalculationIcon;
